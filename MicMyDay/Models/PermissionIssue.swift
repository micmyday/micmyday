import Foundation

/// Capability-specific guidance, separate from transcription failures.
enum PermissionIssue: String, Identifiable, Equatable {
    case microphone, speechRecognition, inputMonitoring, accessibility

    var id: String { rawValue }
    var name: String {
        switch self {
        case .microphone: return L("Microphone")
        case .speechRecognition: return L("Speech Recognition")
        case .inputMonitoring: return L("Input Monitoring")
        case .accessibility: return L("Accessibility")
        }
    }
    var title: String {
        switch self {
        case .microphone: return L("Microphone access needed")
        case .speechRecognition: return L("Speech Recognition access needed")
        case .inputMonitoring: return L("Shortcut needs permission")
        case .accessibility: return L("Automatic paste unavailable")
        }
    }
    var detail: String {
        switch self {
        case .microphone: return L("MicMyDay cannot record until you allow microphone access.")
        case .speechRecognition: return L("Apple Speech needs Speech Recognition access. Local models and other providers do not.")
        case .inputMonitoring: return L("Your modifier-only shortcut needs Input Monitoring. You can still use Start dictation or choose a regular key combination.")
        case .accessibility: return L("Dictation still works, but text is copied instead of pasted automatically. Press ⌘V, or allow Accessibility for automatic pasting.")
        }
    }
    var blocksRecording: Bool { self == .microphone || self == .speechRecognition }

    static func missing(
        microphone: Bool, speech: Bool, accessibility: Bool, inputMonitoring: Bool,
        provider: TranscriptionProviderKind, modifierOnlyShortcut: Bool,
        automaticPaste: Bool
    ) -> [Self] {
        var issues: [Self] = []
        if !microphone { issues.append(.microphone) }
        if provider == .appleSpeech, !speech { issues.append(.speechRecognition) }
        if modifierOnlyShortcut, !inputMonitoring { issues.append(.inputMonitoring) }
        // Accessibility exists only to paste. Reporting it missing while the
        // user has automatic pasting off would be asking for a permission
        // nothing is going to use.
        if automaticPaste, !accessibility { issues.append(.accessibility) }
        return issues
    }
}
