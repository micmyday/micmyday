#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_MODE="local"
DO_BUILD=0
AUTO_RESTART=0
ATTACH_ONLY=0
NOTIFY=1
CUSTOM_APP=""

usage() {
    cat <<'EOF'
Usage: ./watch-micmyday.sh [options]

Launches MicMyDay.app via LaunchServices (preserving Sandbox, Menu Bar, and
TCC permissions), captures stdout/stderr + OSLog + memory metrics, and produces
a full postmortem (plus macOS notification) if the app exits or crashes.

Options:
  --build       Rebuild MicMyDay before launching (make build-local, or make build with --debug)
  --debug       Use Debug build (.build/xcode/Build/Products/Debug/MicMyDay.app)
  --installed   Watch /Applications/MicMyDay.app (keeps existing Team-signed TCC permissions)
  --app PATH    Use a specific MicMyDay.app bundle path
  --attach      Attach to an already-running MicMyDay instead of relaunching it
  --restart     Automatically relaunch after an abnormal exit (default: stop after postmortem)
  --no-notify   Do not show a macOS notification banner when MicMyDay exits
  -h, --help    Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build)
            DO_BUILD=1
            shift
            ;;
        --debug)
            BUILD_MODE="debug"
            shift
            ;;
        --installed)
            CUSTOM_APP="/Applications/MicMyDay.app"
            shift
            ;;
        --app)
            [[ $# -ge 2 ]] || { echo "Error: --app requires a path" >&2; exit 2; }
            CUSTOM_APP="$2"
            shift 2
            ;;
        --attach)
            ATTACH_ONLY=1
            shift
            ;;
        --restart)
            AUTO_RESTART=1
            shift
            ;;
        --no-notify)
            NOTIFY=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "$DO_BUILD" -eq 1 ]]; then
    local_sign_args=()
    use_adhoc=0
    if ! security find-identity -v -p codesigning 2>/dev/null | grep -q 'Apple Development'; then
        echo "[watch] No Apple Development signing identity found in keychain; using ad-hoc signing (-)."
        local_sign_args=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
        use_adhoc=1
    fi
    if [[ "$BUILD_MODE" == "debug" ]]; then
        echo "[watch] Building Debug MicMyDay..."
        xcodegen generate --spec "$SCRIPT_DIR/project.yml" --project "$SCRIPT_DIR"
        xcodebuild -project "$SCRIPT_DIR/MicMyDay.xcodeproj" -scheme MicMyDay \
            -configuration Debug -derivedDataPath "$SCRIPT_DIR/.build/xcode" \
            "${local_sign_args[@]}" build
        built_app="$SCRIPT_DIR/.build/xcode/Build/Products/Debug/MicMyDay.app"
    else
        echo "[watch] Building local Release MicMyDay..."
        LOCAL_BUILD=LOCAL_BUILD xcodegen generate --spec "$SCRIPT_DIR/project.yml" --project "$SCRIPT_DIR"
        LOCAL_BUILD=LOCAL_BUILD xcodebuild -project "$SCRIPT_DIR/MicMyDay.xcodeproj" -scheme MicMyDay \
            -configuration Release -derivedDataPath "$SCRIPT_DIR/.build/xcode" \
            "${local_sign_args[@]}" build
        built_app="$SCRIPT_DIR/.build/xcode/Build/Products/Release/MicMyDay.app"
    fi
    if [[ "$use_adhoc" -eq 1 ]]; then
        echo "[watch] Re-signing embedded frameworks ad-hoc to match app signature..."
        find "$built_app/Contents/Frameworks" -depth \( -name '*.xpc' -o -name '*.app' -o -name '*.framework' -o -name '*.dylib' \) \
            -exec codesign --force --sign - --timestamp=none {} \;
        codesign --force --sign - --entitlements "$SCRIPT_DIR/MicMyDay/Resources/MicMyDay.entitlements" --timestamp=none "$built_app"
    fi
fi

if [[ -n "$CUSTOM_APP" ]]; then
    APP_PATH="$CUSTOM_APP"
elif [[ "$BUILD_MODE" == "debug" ]]; then
    APP_PATH="$SCRIPT_DIR/.build/xcode/Build/Products/Debug/MicMyDay.app"
else
    APP_PATH="$SCRIPT_DIR/.build/xcode/Build/Products/Release/MicMyDay.app"
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "[watch] Error: App bundle not found at: $APP_PATH" >&2
    echo "[watch] Run with --build or run 'make build-local' first." >&2
    exit 1
fi

LOG_ROOT="$SCRIPT_DIR/.build/watch-logs"
mkdir -p "$LOG_ROOT"

CHILD_PIDS=()
OPEN_PID=""
APP_PID=""
STOPPING=0

kill_children() {
    for pid in "${CHILD_PIDS[@]:-}"; do
        if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
        fi
    done
    CHILD_PIDS=()
}

on_signal() {
    STOPPING=1
    echo ""
    echo "[watch] Watcher interrupted; stopping log streams (MicMyDay PID ${APP_PID:-none} left running)."
    kill_children
    exit 0
}

trap on_signal INT TERM
trap kill_children EXIT

notify_user() {
    local title="$1"
    local message="$2"
    [[ "$NOTIFY" -eq 1 ]] || return 0
    /usr/bin/osascript -e "display notification \"${message//\"/\\\"}\" with title \"${title//\"/\\\"}\"" >/dev/null 2>&1 || true
}

run_once() {
    local session_id
    session_id="$(date '+%Y%m%d-%H%M%S')"
    local session_dir="$LOG_ROOT/$session_id"
    mkdir -p "$session_dir"
    ln -sfn "$session_dir" "$LOG_ROOT/latest"

    local stdout_log="$session_dir/stdout.log"
    local stderr_log="$session_dir/stderr.log"
    local oslog_full="$session_dir/oslog-full.log"
    local events_log="$session_dir/events.log"
    local metrics_log="$session_dir/metrics.log"
    local postmortem_file="$session_dir/POSTMORTEM.txt"
    local start_marker="$session_dir/.start-marker"

    : > "$stdout_log"
    : > "$stderr_log"
    : > "$oslog_full"
    : > "$events_log"
    : > "$metrics_log"
    touch "$start_marker"

    local launch_epoch
    launch_epoch="$(date +%s)"
    local launch_ts
    launch_ts="$(date '+%Y-%m-%d %H:%M:%S')"

    OPEN_PID=""
    APP_PID=""

    if [[ "$ATTACH_ONLY" -eq 1 ]]; then
        APP_PID="$(pgrep -n -x MicMyDay 2>/dev/null || true)"
        if [[ -z "$APP_PID" ]]; then
            echo "[watch] ERROR: --attach specified, but no MicMyDay process is running." >&2
            return 1
        fi
        {
            echo "========================================================================"
            echo "[watch] Session: $session_id (attached)"
            echo "[watch] Started: $launch_ts"
            echo "[watch] Logs:    $session_dir"
            echo "========================================================================"
        } | tee -a "$events_log"
    else
        # Stop any existing MicMyDay instance first, otherwise MicMyDayApp.yieldToExistingInstance()
        # immediately exits our new process with exit(0).
        if pgrep -x MicMyDay >/dev/null 2>&1; then
            echo "[watch] Stopping existing MicMyDay instance(s)..." | tee -a "$events_log"
            pkill -x MicMyDay 2>/dev/null || true
            for _ in $(seq 1 30); do
                pgrep -x MicMyDay >/dev/null 2>&1 || break
                sleep 0.2
            done
            if pgrep -x MicMyDay >/dev/null 2>&1; then
                echo "[watch] Existing MicMyDay did not exit on SIGTERM; sending SIGKILL..." | tee -a "$events_log"
                pkill -9 -x MicMyDay 2>/dev/null || true
                sleep 0.3
            fi
        fi

        {
            echo "========================================================================"
            echo "[watch] Session: $session_id"
            echo "[watch] Started: $launch_ts"
            echo "[watch] App:     $APP_PATH"
            echo "[watch] Logs:    $session_dir"
            echo "========================================================================"
        } | tee -a "$events_log"

        # Launch via LaunchServices with -W so we wait until the app exits, while
        # preserving Sandbox, MenuBarExtra, and TCC permissions and capturing stdout/stderr.
        open -W -n "$APP_PATH" -o "$stdout_log" --stderr "$stderr_log" &
        OPEN_PID=$!

        for _ in $(seq 1 75); do
            APP_PID="$(pgrep -n -x MicMyDay 2>/dev/null || true)"
            if [[ -n "$APP_PID" ]]; then
                break
            fi
            if ! kill -0 "$OPEN_PID" 2>/dev/null; then
                break
            fi
            sleep 0.2
        done

        if [[ -z "$APP_PID" ]]; then
            wait "$OPEN_PID" || true
            echo "[watch] ERROR: MicMyDay exited before a PID could be observed!" | tee -a "$events_log"
            echo "[watch] stderr:" | tee -a "$events_log"
            cat "$stderr_log" | tee -a "$events_log"
            return 1
        fi
    fi

    local app_cmd
    app_cmd="$(ps -p "$APP_PID" -o command= 2>/dev/null || echo unknown)"
    echo "[watch] MicMyDay running: PID=$APP_PID" | tee -a "$events_log"
    echo "[watch] Binary:           $app_cmd" | tee -a "$events_log"

    # 1. Stream OSLog for this exact PID.
    /usr/bin/log stream --style compact --info --predicate "processID == $APP_PID" \
        > "$oslog_full" 2>&1 &
    CHILD_PIDS+=($!)

    # Filter high-signal OSLog lines into events.log + console (excluding noisy Metal shader compile warnings).
    (
        tail -n +1 -F "$oslog_full" 2>/dev/null | awk '
            /Metal Compiler Warning/ { next }
            /\[com\.micmyday\.app:/ ||
            /\[com\.apple\.AppKit:Application\]/ ||
            /\[com\.apple\.AppKit:AutomaticTermination\]/ ||
            /\[com\.apple\.FrontBoard:SceneClient\]/ ||
            /\[com\.apple\.BaseBoard:/ ||
            / E  MicMyDay\[/ ||
            / F  MicMyDay\[/ ||
            /throwing -/ ||
            /NSException|terminat|abort|crash|Sparkle|AudioRecorder|VoiceActivation/ {
                print "[oslog] " $0;
                fflush();
            }
        ' | tee -a "$events_log"
    ) &
    CHILD_PIDS+=($!)

    # 2. Stream stderr & stdout directly to events.log + console.
    (
        tail -n +1 -F "$stderr_log" 2>/dev/null | sed -u 's/^/[stderr] /' | tee -a "$events_log"
    ) &
    CHILD_PIDS+=($!)

    (
        tail -n +1 -F "$stdout_log" 2>/dev/null | sed -u 's/^/[stdout] /' | tee -a "$events_log"
    ) &
    CHILD_PIDS+=($!)

    # 3. Periodic resource monitor (RSS, CPU, state).
    (
        while kill -0 "$APP_PID" 2>/dev/null; do
            local now stats rss_kb rss_mb cpu state
            now="$(date '+%Y-%m-%d %H:%M:%S')"
            stats="$(ps -p "$APP_PID" -o rss=,%cpu=,state= 2>/dev/null || true)"
            if [[ -n "$stats" ]]; then
                read -r rss_kb cpu state <<< "$stats"
                rss_mb=$(( rss_kb / 1024 ))
                printf '%s pid=%s rss=%sMB cpu=%s%% state=%s\n' "$now" "$APP_PID" "$rss_mb" "$cpu" "$state" >> "$metrics_log"
                if (( rss_mb >= 6500 )); then
                    echo "[watch] WARNING $now: High memory usage rss=${rss_mb}MB cpu=${cpu}%" | tee -a "$events_log"
                fi
            fi
            sleep 30
        done
    ) &
    CHILD_PIDS+=($!)

    # Wait for the app to exit.
    local open_status=0
    if [[ -n "$OPEN_PID" ]]; then
        wait "$OPEN_PID" || open_status=$?
    fi
    # Extra guard (and primary wait loop in --attach mode).
    while kill -0 "$APP_PID" 2>/dev/null; do
        sleep 0.5
    done

    local exit_epoch exit_ts uptime_s
    exit_epoch="$(date +%s)"
    exit_ts="$(date '+%Y-%m-%d %H:%M:%S')"
    uptime_s=$(( exit_epoch - launch_epoch ))

    # Let macOS daemons (loginwindow, runningboardd, ReportCrash) finish writing logs/reports.
    sleep 2
    kill_children

    # Collect postmortem system logs from the last 25 seconds for this PID.
    local sys_log="$session_dir/postmortem-system.log"
    /usr/bin/log show --last 25s --info --style compact \
        --predicate "processID == $APP_PID OR eventMessage CONTAINS \"$APP_PID\" OR (process IN {\"loginwindow\", \"ReportCrash\", \"runningboardd\", \"launchd\", \"ControlCenter\"} AND eventMessage CONTAINS[c] \"micmyday\")" \
        > "$sys_log" 2>&1 || true

    # Look for any crash report (.ips / .diag) created after this launch.
    local crash_reports=()
    while IFS= read -r report; do
        [[ -n "$report" ]] && crash_reports+=("$report")
    done < <(
        find "$HOME/Library/Logs/DiagnosticReports" "/Library/Logs/DiagnosticReports" \
            -maxdepth 1 -type f \( -name '*MicMyDay*' -o -name 'JetsamEvent*' \) \
            -newer "$start_marker" 2>/dev/null || true
    )

    # Determine exit classification from system logs + crash reports.
    local classification="UNKNOWN (no crash report and no voluntary termination logged)"
    local is_abnormal=1

    if grep -qE 'RBSProcessExitContext\| voluntary|\[com\.apple\.AppKit:Application\] terminate:' "$sys_log" 2>/dev/null; then
        if grep -q 'kLSNotifyApplicationAbnormalDeath' "$sys_log" 2>/dev/null; then
            classification="ABNORMAL DEATH during termination (see postmortem logs)"
            is_abnormal=1
        else
            classification="CLEAN / VOLUNTARY QUIT (NSApplication terminate:)"
            is_abnormal=0
        fi
    fi

    if grep -q 'kLSNotifyApplicationAbnormalDeath' "$sys_log" 2>/dev/null; then
        classification="ABNORMAL DEATH / CRASH OR SIGNAL KILL (kLSNotifyApplicationAbnormalDeath)"
        is_abnormal=1
    fi

    if [[ "${#crash_reports[@]}" -gt 0 ]]; then
        for r in "${crash_reports[@]}"; do
            if [[ "$(basename "$r")" == MicMyDay* ]]; then
                classification="CRASH REPORT WRITTEN ($(basename "$r"))"
                is_abnormal=1
                cp "$r" "$session_dir/" 2>/dev/null || true
            fi
        done
    fi

    # Extract key system exit lines (RunningBoard exit context, launchd, ReportCrash, loginwindow).
    local key_exit_lines
    key_exit_lines="$(grep -E 'RBSProcessExitContext|AbnormalDeath|appDeath|terminate:|Exiting|ReportCrash|SIG|killed|Jetsam|exception|throwing -|fatal|Assertion' "$sys_log" 2>/dev/null | tail -n 40 || true)"

    {
        echo ""
        echo "========================================================================"
        echo "MICMYDAY EXITED"
        echo "========================================================================"
        echo "PID:            $APP_PID"
        echo "Started:        $launch_ts"
        echo "Exited:         $exit_ts (uptime: ${uptime_s}s)"
        echo "open -W status: $open_status"
        echo "Classification: $classification"
        echo "Session dir:    $session_dir"
        if [[ "${#crash_reports[@]}" -gt 0 ]]; then
            echo "Crash reports:"
            for r in "${crash_reports[@]}"; do
                echo "  - $r"
            done
        else
            echo "Crash reports:  none found in DiagnosticReports"
        fi
        echo ""
        echo "--- Last resource sample ---"
        tail -n 3 "$metrics_log" 2>/dev/null || echo "(none)"
        echo ""
        echo "--- Key system exit lines (postmortem-system.log) ---"
        if [[ -n "$key_exit_lines" ]]; then
            printf '%s\n' "$key_exit_lines"
        else
            echo "(none matched — inspect $sys_log)"
        fi
        echo ""
        echo "--- Last 30 lines of stderr.log ---"
        if [[ -s "$stderr_log" ]]; then
            tail -n 30 "$stderr_log"
        else
            echo "(empty)"
        fi
        echo ""
        echo "--- Last 30 lines of stdout.log ---"
        if [[ -s "$stdout_log" ]]; then
            tail -n 30 "$stdout_log"
        else
            echo "(empty)"
        fi
        echo ""
        echo "--- Last 30 lines of events.log ---"
        tail -n 30 "$events_log" 2>/dev/null || true
        echo "========================================================================"
    } | tee "$postmortem_file"

    if [[ "$is_abnormal" -eq 1 ]]; then
        notify_user "MicMyDay Crashed / Exited Abnormally" "$classification (PID $APP_PID). Log: $postmortem_file"
        return 1
    else
        notify_user "MicMyDay Quit" "Exited cleanly after ${uptime_s}s (PID $APP_PID)."
        return 0
    fi
}

while true; do
    if run_once; then
        # Clean quit: stop watching.
        break
    else
        if [[ "$STOPPING" -eq 1 ]] || [[ "$AUTO_RESTART" -eq 0 ]]; then
            break
        fi
        echo "[watch] --restart enabled: relaunching MicMyDay in 2 seconds..."
        sleep 2
    fi
done
