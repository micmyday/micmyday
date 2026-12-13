import Foundation

/// Keeps the display from dimming and sleeping while somebody is dictating.
///
/// A person dictating touches neither the keyboard nor the trackpad, which is
/// exactly what macOS takes for nobody being there. On battery the display
/// dims after a minute or two and then sleeps, in the middle of a sentence,
/// and takes the indicator and the live words with it.
///
/// Held for a recording and nothing else. Voice activation can sit listening
/// all day, and holding the display for that would mean it never slept again.
@MainActor
final class DisplayWakeLock {
    private let begin: (String) -> NSObjectProtocol
    private let end: (NSObjectProtocol) -> Void
    private var activity: NSObjectProtocol?

    /// The two closures are the seam for a test: asking macOS for the real
    /// thing from a test run would keep the developer's display awake, and
    /// there would still be nothing to assert on.
    init(
        begin: @escaping (String) -> NSObjectProtocol = { reason in
            ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: reason)
        },
        end: @escaping (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.begin = begin
        self.end = end
    }

    var isHeld: Bool { activity != nil }

    /// Safe to call with the same answer twice. The phase that drives this
    /// changes for many reasons, and asking macOS a second time while the
    /// first request is still held would leave one that nothing ever ends.
    func hold(_ wanted: Bool) {
        if wanted {
            if activity == nil { activity = begin("Dictating") }
        } else if let held = activity {
            end(held)
            activity = nil
        }
    }
}
