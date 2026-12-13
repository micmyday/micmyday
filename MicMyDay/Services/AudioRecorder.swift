import AVFoundation
import AudioToolbox
import Foundation
import OSLog

enum AudioRecorderError: LocalizedError {
    case microphoneDenied
    case unavailableInput
    case deviceConfigurationFailed(String, OSStatus)
    case notRecording
    case noAudioCaptured(String)
    case silentInput(String, Float)
    case writeFailed(Error)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return L("Microphone access is required. Enable it in System Settings → Privacy & Security → Microphone.")
        case .unavailableInput:
            return L("No usable microphone input is available.")
        case let .deviceConfigurationFailed(name, status):
            return L("MicMyDay could not use the selected microphone “\(name)” (macOS error \(String(status))).")
        case .notRecording:
            return L("There is no active recording to stop.")
        case let .noAudioCaptured(name):
            return L("The selected microphone “\(name)” delivered no audio frames. Choose another input device in Settings → Recording.")
        case let .silentInput(name, peakDecibels):
            return String(
                format: L("The selected microphone “%@” produced a very weak signal (peak %.0f dBFS). Check that it is connected and unmuted, or choose another input device in Settings → Recording."),
                name,
                peakDecibels
            )
        case let .writeFailed(error):
            return L("The microphone recording could not be saved: \(error.localizedDescription)")
        }
    }
}

final class AudioRecorder {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.micmyday.app",
        category: "AudioRecorder"
    )
    private static let minimumUsableAmplitude: Float = 0.001

    private var engine = AVAudioEngine()
    private var configurationObserver: NSObjectProtocol?

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }
    private var audioFile: AVAudioFile?
    private var outputURL: URL?
    private var writingError: Error?
    private var tapInstalled = false
    /// True while a microphone is deliberately kept open after capture ended.
    private(set) var holdingInput = false
    /// Guards the handover of the capture flag and the file between the audio
    /// thread, which writes buffers, and the caller that finalizes them. The
    /// tap keeps running while a wireless headset is held open, so without this
    /// a buffer can pass the capture check and then write into a file that is
    /// being closed and handed to transcription.
    /// Called once per recording, when the first buffer arrives from the
    /// device. That is the only honest signal that the microphone is genuinely
    /// listening: `start()` returning means the graph was built, which on a
    /// wireless headset happens a second or so before any audio flows.
    private var onFirstBuffer: (@MainActor () -> Void)?
    private var sawFirstBuffer = false

    /// Set before `start()`, never after: a wireless headset can deliver its
    /// first buffer while `start()` is still returning, and a handler installed
    /// afterwards would miss the only event it exists to catch.
    ///
    /// Takes the same lock as the tap, because the tap reads this on the audio
    /// thread while the caller writes it on the main actor.
    func setFirstBufferHandler(_ handler: (@MainActor () -> Void)?) {
        captureLock.lock()
        onFirstBuffer = handler
        sawFirstBuffer = false
        captureLock.unlock()
    }

    private let captureLock = NSLock()
    private var capturing = false
    private let meteringLock = NSLock()
    private var capturedFrameCount: AVAudioFramePosition = 0
    private var maximumObservedAmplitude: Float = 0
    private var lastLevelEmissionUptime: TimeInterval = 0
    private var activeDeviceName: String?
    private var activeSampleRate: Double = 0

    // Auto-stop on silence (peak-amplitude thresholds; the recorder already
    // meters every buffer, so the detector adds no measurable cost).
    private static let speechPeakThreshold: Float = 0.04
    private static let silencePeakThreshold: Float = 0.012
    private var silenceAutoStopSeconds: Double = 0
    private var speechDetected = false
    private var silenceFrames: AVAudioFramePosition = 0
    private var autoStopFired = false

    /// Called from the audio render thread with a normalized 0...1 meter value.
    var onInputLevel: ((Float) -> Void)?

    /// The audio hardware changed while a recording was running.
    ///
    /// The engine has already stopped itself by the time this fires, so no more
    /// audio is coming. Finishing the take with what was captured is the only
    /// outcome that keeps the words somebody already said; waiting for a stop
    /// that will never produce more loses the whole dictation.
    var onCaptureInterrupted: (() -> Void)?

    /// The chosen microphone was gone and another was used instead.
    ///
    /// Worth telling somebody about: the recording works, but it was not made
    /// with the device they picked, and a dictation captured on the laptop lid
    /// microphone instead of a headset sounds like the transcription got worse
    /// for no reason.
    var onInputFellBack: ((String) -> Void)?

    /// Every captured buffer, as it arrives, for anything that transcribes
    /// while the user is still speaking.
    ///
    /// Called on the audio thread, inside the capture lock. Whatever is on the
    /// other end must return immediately and must not touch the main actor:
    /// blocking here drops audio, and dropped audio is the recording.
    ///
    /// Stored behind the same lock the audio thread reads it under. Assigning
    /// it from the main actor while that thread is reading it is a race on the
    /// closure itself, and clearing it releases the captured object underneath
    /// a thread about to call it.
    var onBuffer: ((AVAudioPCMBuffer) -> Void)? {
        get {
            captureLock.lock()
            defer { captureLock.unlock() }
            return bufferHandler
        }
        set {
            captureLock.lock()
            bufferHandler = newValue
            captureLock.unlock()
        }
    }

    private var bufferHandler: ((AVAudioPCMBuffer) -> Void)?

    /// Called on the main queue once when speech has been followed by the
    /// configured stretch of silence. Only fires if enabled via start(...).
    var onSilenceAutoStop: (() -> Void)?

    var isRecording: Bool { engine.isRunning }

    static var microphoneAuthorizationStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophoneAccess() async -> Bool {
        switch microphoneAuthorizationStatus {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    /// Warms Core Audio's device lookup. The capture graph is built at start,
    /// once the current device format and the recording tap are configured.
    func prewarm(inputDeviceUID: String?) {
        guard !engine.isRunning, Self.microphoneAuthorizationStatus == .authorized else { return }
        guard let device = try? AudioInputDeviceManager.resolveInputDevice(uid: inputDeviceUID),
              let audioUnit = engine.inputNode.audioUnit else { return }
        // Warming a wireless headset would mean holding it in its microphone
        // profile the whole time the app is idle, which costs battery and makes
        // anything the user is listening to sound worse. The delay on the first
        // press is the better trade.
        guard !device.isWireless else { return }
        var deviceID = device.deviceID
        guard AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        ) == noErr else { return }
        _ = engine.inputNode.inputFormat(forBus: 0)
    }

    /// silenceAutoStopSeconds: 0 disables silence auto-stop; a positive value
    /// fires onSilenceAutoStop after speech is followed by that much silence.
    ///
    /// **Works down a list of microphones rather than failing on the first.**
    /// Audio hardware on a Mac is not stable: device IDs are renumbered when
    /// anything is plugged in, a headset renegotiates its sample rate entering
    /// and leaving its communication profile, and a laptop in clamshell keeps
    /// advertising a built-in microphone it cannot actually use. Any of those
    /// makes one device refuse to start — `-10868`, format not supported — and
    /// treating that as "dictation is broken" put an error in front of somebody
    /// who had a working microphone attached the whole time.
    ///
    /// So the preferred device is tried, twice because Core Audio needs a
    /// moment to settle mid-change, and then every other input in turn. The
    /// user is told when the microphone that ended up being used is not the one
    /// they chose, because a recording made on the wrong device is otherwise
    /// just a transcription that got mysteriously worse.
    @discardableResult
    func start(inputDeviceUID: String?, silenceAutoStopSeconds: Double = 0) async throws -> AudioInputDevice {
        let candidates = Self.candidates(preferring: inputDeviceUID)
        guard !candidates.isEmpty else { throw AudioRecorderError.unavailableInput }

        var lastError: Error?
        for (index, device) in candidates.enumerated() {
            let label = device?.name ?? L("the system microphone")
            // The preferred device gets a second go: a failure during a
            // configuration change is usually gone a quarter of a second later,
            // and silently moving to another microphone because of a transient
            // would be the wrong cure.
            let attempts = index == 0 ? 2 : 1
            for attempt in 0..<attempts {
                try Task.checkCancellation()
                do {
                    let started = try await attemptStart(
                        device: device, silenceAutoStopSeconds: silenceAutoStopSeconds)
                    if Self.shouldAnnounce(startedUID: started.uid, attemptIndex: index, chosenUID: inputDeviceUID) {
                        onInputFellBack?(started.name)
                    }
                    return started
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                    Self.logger.notice(
                        "\(label, privacy: .public) would not start (\(error.localizedDescription, privacy: .public))")
                    if attempt + 1 < attempts {
                        try await Task.sleep(nanoseconds: 250_000_000)
                    }
                }
            }
        }
        throw lastError ?? AudioRecorderError.unavailableInput
    }

    /// Whether to say which microphone a recording ended up on.
    ///
    /// Whenever it is not the one chosen in Settings. That used to be judged
    /// by position in the list alone, which missed the commonest case: the
    /// chosen microphone unplugged or switched off. It is then not in the
    /// list at all, the Mac's own input is the first thing tried, and the
    /// recording went ahead on it without a word. The same rule also stops
    /// the notice when the chosen microphone refused once and then started
    /// through the unbound attempt, which is still the chosen microphone.
    ///
    /// Somebody who left the choice to the Mac chose nothing to differ from,
    /// so for them it is still the position that counts: said only when the
    /// Mac's own input would not start and another had to be used.
    static func shouldAnnounce(startedUID: String, attemptIndex: Int, chosenUID: String?) -> Bool {
        let chosen = (chosenUID ?? "").trimmingCharacters(in: .whitespaces)
        if chosen.isEmpty { return attemptIndex > 0 }
        return startedUID != chosen
    }

    /// Every way of getting a microphone, best first.
    ///
    /// `nil` means "do not bind a device" — the engine's own aggregate, which
    /// is the only thing that can open hardware it otherwise refuses. It sits
    /// second rather than first so an explicit choice in Settings is still
    /// honoured, and first when there is no explicit choice, because then it is
    /// simply the better way of saying "the system microphone".
    private static func candidates(preferring uid: String?) -> [AudioInputDevice?] {
        let all = (try? AudioInputDeviceManager.inputDevices()) ?? []
        let chosen = try? AudioInputDeviceManager.resolveInputDevice(uid: uid)
        let wantsSpecificDevice = !(uid ?? "").trimmingCharacters(in: .whitespaces).isEmpty

        var ordered: [AudioInputDevice?] = []
        var seen = Set<AudioDeviceID>()
        func add(_ device: AudioInputDevice?) {
            guard let device else { return }
            guard seen.insert(device.deviceID).inserted else { return }
            ordered.append(device)
        }

        if wantsSpecificDevice { add(chosen) }
        // The unbound attempt. Always present, always before the scattergun.
        ordered.append(nil)
        all.forEach { add($0) }
        return ordered
    }

    @discardableResult
    private func attemptStart(device requested: AudioInputDevice?,
                              silenceAutoStopSeconds: Double) async throws -> AudioInputDevice {
        guard await Self.requestMicrophoneAccess() else {
            throw AudioRecorderError.microphoneDenied
        }
        self.silenceAutoStopSeconds = max(0, silenceAutoStopSeconds)

        if holdingInput {
            // A previous dictation is still holding a wireless headset open so
            // its closing cue could be heard. It is finished with; take the
            // microphone back rather than trying to stop a recording that has
            // already ended.
            releaseInput()
        } else if engine.isRunning {
            // Discard any stale running take cleanly rather than calling stop()
            // (which would leak its temp file or throw on silence and abort the
            // new recording before it starts).
            cancel(holdingInputOpen: false)
        }
        // A hardware change can stop the engine without removing its tap.
        // Rebuild the graph so neither that tap nor the old device format survives.
        removeInputTapIfNeeded()
        engine = AVAudioEngine()
        observeConfigurationChanges()

        let input = engine.inputNode
        guard let audioUnit = input.audioUnit else {
            throw AudioRecorderError.unavailableInput
        }

        // **`nil` means: do not bind a device, let the engine choose.**
        //
        // Binding `kAudioOutputUnitProperty_CurrentDevice` is the ordinary way
        // to record from a particular microphone, and for most devices it is
        // right. But it bypasses the private aggregate device AVAudioEngine
        // builds for itself, and that aggregate is what makes awkward hardware
        // usable: a headset's communication endpoint is fixed at 16 kHz and
        // carries both an input and an output stream, which the engine refuses
        // outright — `-10868`, format not supported — while the same device
        // reached through the engine's own aggregate records perfectly at
        // 48 kHz because the aggregate resamples it.
        //
        // So an unbound attempt is not a lesser fallback; for the system's
        // current input it is the path that works.
        let selectedDevice: AudioInputDevice
        if let requested {
            var deviceID = requested.deviceID
            let deviceStatus = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard deviceStatus == noErr else {
                throw AudioRecorderError.deviceConfigurationFailed(requested.name, deviceStatus)
            }
            selectedDevice = requested
        } else {
            // Named for the log and the interface by what macOS is actually
            // using, since the aggregate the engine builds has a name of its
            // own that would mean nothing to anybody.
            selectedDevice = (try? AudioInputDeviceManager.resolveInputDevice(uid: nil))
                ?? AudioInputDevice.systemDefaultPlaceholder
        }

        // Kept only as a liveness check on the input: a node reporting no
        // channels has nothing behind it. Its sample rate is deliberately not
        // used for anything — see the tap.
        let probe = input.inputFormat(forBus: 0)
        guard probe.channelCount > 0, probe.sampleRate > 0 else {
            throw AudioRecorderError.unavailableInput
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MicMyDay-\(UUID().uuidString)")
            .appendingPathExtension("wav")

        writingError = nil
        outputURL = url
        activeDeviceName = selectedDevice.name
        // Both of these wait for the first buffer; see the tap below for why.
        audioFile = nil
        activeSampleRate = 0
        resetMetering()

        captureLock.lock()
        capturing = true
        captureLock.unlock()
        do {
            // AVAudioEngine raises Objective-C exceptions for tap/graph failures;
            // a Swift do/catch alone cannot catch them.
            try ObjCException.catching {
                // **`nil`, never a format read a moment ago.** `inputFormat`
                // is read before the engine runs and can still describe the
                // previous device: measured at 48 kHz while the hardware had
                // already moved to 24 kHz. `installTap` checks what it is given
                // against the live hardware and raises when they disagree, so
                // connecting AirPods between two dictations broke every
                // recording that followed. Passing `nil` makes the node use its
                // own current format, and two formats that can disagree stop
                // existing.
                input.installTap(onBus: 0, bufferSize: 1_024, format: nil) { [weak self] buffer, _ in
                    guard let self else { return }
                    self.captureLock.lock()
                    defer { self.captureLock.unlock() }
                    guard self.capturing, self.writingError == nil else { return }
                    // Opened here, in the format the audio actually arrived in
                    // rather than one predicted before it started flowing.
                    if self.audioFile == nil {
                        do {
                            self.audioFile = try AVAudioFile(
                                forWriting: url, settings: buffer.format.settings)
                            self.activeSampleRate = buffer.format.sampleRate
                            Self.logger.info(
                                "Capture format: sampleRate=\(buffer.format.sampleRate), channels=\(buffer.format.channelCount)")
                        } catch {
                            self.writingError = error
                            return
                        }
                    }
                    if !self.sawFirstBuffer, let announce = self.onFirstBuffer {
                        self.sawFirstBuffer = true
                        self.onFirstBuffer = nil
                        Task { @MainActor in announce() }
                    }
                    self.observe(buffer)
                    // Before the file write, so live recognition is not held up by
                    // disk, and outside any concern about the write failing: the file
                    // is the fallback, not the only path.
                    self.bufferHandler?(buffer)
                    do {
                        try self.audioFile?.write(from: buffer)
                    } catch {
                        self.writingError = error
                    }
                }
            }
            tapInstalled = true
            try ObjCException.catching { engine.prepare() }
            try engine.start()
        } catch {
            Self.logger.error("Microphone startup failed: \(error.localizedDescription, privacy: .public)")
            captureLock.lock()
            capturing = false
            captureLock.unlock()
            // The failed graph may be partly configured; never reuse it.
            if engine.isRunning { engine.stop() }
            removeInputTapIfNeeded()
            if let configurationObserver {
                NotificationCenter.default.removeObserver(configurationObserver)
                self.configurationObserver = nil
            }
            engine = AVAudioEngine()
            audioFile = nil
            outputURL = nil
            activeDeviceName = nil
            activeSampleRate = 0
            resetMetering()
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        Self.logger.info(
            // The rate is deliberately absent. What is readable here is exactly
            // the value that proved untrustworthy; the real one is logged by
            // the tap, from the first buffer that arrives.
            "Recording started: device=\(selectedDevice.name, privacy: .public), deviceID=\(selectedDevice.deviceID)"
        )

        return selectedDevice
    }

    /// Finishes the recording and gives back the file.
    ///
    /// `holdingInputOpen` leaves the microphone running afterwards, for a
    /// wireless headset. Releasing it makes macOS switch the headset back out
    /// of its microphone profile, and that switch destroys any cue playing at
    /// the time, so the caller keeps the input until the last cue has been
    /// heard and then calls `releaseInput()`. Capture itself stops here either
    /// way: no audio recorded after this point reaches the file.
    func stop(holdingInputOpen: Bool = false) throws -> URL {
        guard let outputURL else { throw AudioRecorderError.notRecording }

        // Taken before anything is torn down: once this returns, no buffer
        // already in flight is still writing to the file.
        captureLock.lock()
        capturing = false
        captureLock.unlock()

        holdingInput = holdingInputOpen
        if !holdingInputOpen {
            if engine.isRunning {
                engine.stop()
            }
            removeInputTapIfNeeded()
        }
        audioFile = nil
        self.outputURL = nil
        let deviceName = activeDeviceName ?? L("Unknown Input")
        activeDeviceName = nil
        let sampleRate = activeSampleRate
        activeSampleRate = 0
        let meter = meteringSnapshotAndReset()
        onInputLevel?(0)

        let peakDecibels = Self.decibels(for: meter.maximumAmplitude)
        let duration = sampleRate > 0 ? Double(meter.frames) / sampleRate : 0
        Self.logger.info(
            "Recording stopped: device=\(deviceName, privacy: .public), duration=\(duration, format: .fixed(precision: 2))s, frames=\(meter.frames), peak=\(peakDecibels, format: .fixed(precision: 1))dBFS"
        )

        if let writingError {
            self.writingError = nil
            try? FileManager.default.removeItem(at: outputURL)
            throw AudioRecorderError.writeFailed(writingError)
        }

        guard meter.frames > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw AudioRecorderError.noAudioCaptured(deviceName)
        }
        guard meter.maximumAmplitude >= Self.minimumUsableAmplitude else {
            try? FileManager.default.removeItem(at: outputURL)
            throw AudioRecorderError.silentInput(deviceName, peakDecibels)
        }

        return outputURL
    }

    /// Throws the recording away.
    ///
    /// `holdingInputOpen` keeps a wireless headset's microphone running, for
    /// the same reason `stop(holdingInputOpen:)` does: the failure cue still
    /// has to be heard, and letting the microphone go first is what destroys
    /// it. The caller releases it afterwards.
    func cancel(holdingInputOpen: Bool = false) {
        captureLock.lock()
        capturing = false
        captureLock.unlock()
        holdingInput = holdingInputOpen
        if !holdingInputOpen {
            if engine.isRunning {
                engine.stop()
            }
            removeInputTapIfNeeded()
        }
        audioFile = nil
        writingError = nil
        activeDeviceName = nil
        activeSampleRate = 0
        resetMetering()
        onInputLevel?(0)
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        outputURL = nil
    }

    /// Lets go of a microphone that `stop(holdingInputOpen:)` kept open.
    /// Safe to call when nothing is held.
    func releaseInput() {
        captureLock.lock()
        capturing = false
        captureLock.unlock()
        holdingInput = false
        if engine.isRunning {
            engine.stop()
        }
        removeInputTapIfNeeded()
    }

    /// Notices the hardware changing underneath a running recording.
    ///
    /// **AVAudioEngine stops itself on a configuration change and tells nobody
    /// who did not ask.** Connecting AirPods mid-sentence stops the engine, the
    /// tap goes quiet, and the dictation runs on against a microphone that is
    /// no longer delivering anything — ending in "no audio frames" for a take
    /// the user watched being recorded.
    private func observeConfigurationChanges() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        // Filtered by `object: engine` rather than comparing against `self.engine`
        // inside the block: every `AVAudioEngine` posts its own (so the voice
        // listener's must not end a dictation), and filtering here avoids reading
        // `self.engine` from an arbitrary notification thread while it is replaced.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.captureLock.lock()
            let wasCapturing = self.capturing
            self.captureLock.unlock()
            Self.logger.notice(
                "Audio configuration changed while capturing=\(wasCapturing, privacy: .public)")
            guard wasCapturing else { return }
            self.onCaptureInterrupted?()
        }
    }

    private func removeInputTapIfNeeded() {
        guard tapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    private func observe(_ buffer: AVAudioPCMBuffer) {
        let amplitude = Self.maximumAmplitude(in: buffer)
        let now = ProcessInfo.processInfo.systemUptime
        var shouldEmitLevel = false
        var shouldFireAutoStop = false
        meteringLock.lock()
        capturedFrameCount += AVAudioFramePosition(buffer.frameLength)
        maximumObservedAmplitude = max(maximumObservedAmplitude, amplitude)
        if now - lastLevelEmissionUptime >= 0.05 {
            lastLevelEmissionUptime = now
            shouldEmitLevel = true
        }
        if silenceAutoStopSeconds > 0, !autoStopFired, activeSampleRate > 0 {
            if amplitude >= Self.speechPeakThreshold {
                speechDetected = true
                silenceFrames = 0
            } else if amplitude < Self.silencePeakThreshold {
                silenceFrames += AVAudioFramePosition(buffer.frameLength)
            } else {
                silenceFrames = 0
            }
            if speechDetected, Double(silenceFrames) / activeSampleRate >= silenceAutoStopSeconds {
                autoStopFired = true
                shouldFireAutoStop = true
            }
        }
        meteringLock.unlock()
        if shouldEmitLevel {
            onInputLevel?(Self.normalizedMeterLevel(for: amplitude))
        }
        if shouldFireAutoStop {
            DispatchQueue.main.async { [weak self] in
                self?.onSilenceAutoStop?()
            }
        }
    }

    private func resetMetering() {
        meteringLock.lock()
        capturedFrameCount = 0
        maximumObservedAmplitude = 0
        lastLevelEmissionUptime = 0
        speechDetected = false
        silenceFrames = 0
        autoStopFired = false
        meteringLock.unlock()
    }

    private func meteringSnapshotAndReset() -> (frames: AVAudioFramePosition, maximumAmplitude: Float) {
        meteringLock.lock()
        let snapshot = (capturedFrameCount, maximumObservedAmplitude)
        capturedFrameCount = 0
        maximumObservedAmplitude = 0
        lastLevelEmissionUptime = 0
        meteringLock.unlock()
        return snapshot
    }

    private static func decibels(for amplitude: Float) -> Float {
        guard amplitude > 0 else { return -120 }
        return 20 * log10(amplitude)
    }

    private static func normalizedMeterLevel(for amplitude: Float) -> Float {
        let decibels = max(-60, decibels(for: amplitude))
        return min(1, max(0, (decibels + 60) / 60))
    }

    private static func maximumAmplitude(in buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return 0 }

        let isInterleaved = buffer.format.isInterleaved
        let bufferCount = isInterleaved ? 1 : channelCount
        let samplesPerBuffer = frameCount * (isInterleaved ? channelCount : 1)
        var maximum: Float = 0

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let channelData = buffer.floatChannelData else { return 0 }
            for channel in 0 ..< bufferCount {
                for index in 0 ..< samplesPerBuffer {
                    maximum = max(maximum, abs(channelData[channel][index]))
                }
            }
        case .pcmFormatFloat64:
            let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            for audioBuffer in audioBuffers {
                guard let data = audioBuffer.mData else { continue }
                let sampleCount = Int(audioBuffer.mDataByteSize) / MemoryLayout<Double>.stride
                let samples = data.assumingMemoryBound(to: Double.self)
                for index in 0 ..< sampleCount {
                    maximum = max(maximum, Float(abs(samples[index])))
                }
            }
        case .pcmFormatInt16:
            guard let channelData = buffer.int16ChannelData else { return 0 }
            for channel in 0 ..< bufferCount {
                for index in 0 ..< samplesPerBuffer {
                    let value = abs(Int32(channelData[channel][index]))
                    maximum = max(maximum, Float(value) / Float(Int16.max))
                }
            }
        case .pcmFormatInt32:
            guard let channelData = buffer.int32ChannelData else { return 0 }
            for channel in 0 ..< bufferCount {
                for index in 0 ..< samplesPerBuffer {
                    let value = abs(Int64(channelData[channel][index]))
                    maximum = max(maximum, Float(value) / Float(Int32.max))
                }
            }
        case .otherFormat:
            // The input node normally provides linear PCM. Avoid classifying an
            // unfamiliar but valid format as silence solely because it cannot be metered.
            return 1
        @unknown default:
            return 1
        }
        return maximum
    }
}
