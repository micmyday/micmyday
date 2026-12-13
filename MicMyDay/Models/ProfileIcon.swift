import Foundation

/// The 30 glyphs a rewrite profile can be given.
///
/// Deliberately a curated set rather than emoji or an open SF Symbols browser.
/// The constraint that sets the list is the mini overlay: every glyph has to
/// read at 10pt in a 16pt corner badge, so anything with fine detail is out.
struct ProfileIcon: Identifiable, Hashable {
    /// The design's Lucide name, kept as the stored identifier so the two sides
    /// of the handoff stay comparable.
    let id: String
    /// What ships: the SF Symbol equivalent from IconMap.md.
    let symbol: String
    let title: String

    static let all: [ProfileIcon] = [
        // Cleaning up prose
        ProfileIcon(id: "wand-sparkles", symbol: "wand.and.stars", title: L("Wand")),
        ProfileIcon(id: "sparkles", symbol: "sparkles", title: L("Sparkles")),
        ProfileIcon(id: "eraser", symbol: "eraser", title: L("Eraser")),
        ProfileIcon(id: "spell-check", symbol: "textformat.abc", title: L("Spelling")),
        ProfileIcon(id: "pilcrow", symbol: "paragraphsign", title: L("Paragraph")),
        // Code
        ProfileIcon(id: "terminal", symbol: "terminal", title: L("Terminal")),
        ProfileIcon(id: "code", symbol: "chevron.left.forwardslash.chevron.right", title: L("Code")),
        ProfileIcon(id: "git-branch", symbol: "arrow.triangle.branch", title: L("Branch")),
        ProfileIcon(id: "bug", symbol: "ant.circle", title: L("Bug")),
        ProfileIcon(id: "braces", symbol: "curlybraces", title: L("Braces")),
        // Messages
        ProfileIcon(id: "mail", symbol: "envelope", title: L("Mail")),
        ProfileIcon(id: "message-square", symbol: "bubble.left", title: L("Message")),
        ProfileIcon(id: "send", symbol: "paperplane", title: L("Send")),
        ProfileIcon(id: "at-sign", symbol: "at", title: L("Mention")),
        ProfileIcon(id: "megaphone", symbol: "megaphone", title: L("Announcement")),
        // Documents
        ProfileIcon(id: "file-text", symbol: "doc.text", title: L("Document")),
        ProfileIcon(id: "notebook-pen", symbol: "square.and.pencil", title: L("Notes")),
        ProfileIcon(id: "list-checks", symbol: "checklist", title: L("Checklist")),
        ProfileIcon(id: "clipboard-list", symbol: "list.bullet.clipboard", title: L("Clipboard")),
        ProfileIcon(id: "quote", symbol: "quote.opening", title: L("Quote")),
        // Fields of work
        ProfileIcon(id: "brain", symbol: "brain", title: L("Brain")),
        ProfileIcon(id: "graduation-cap", symbol: "graduationcap", title: L("Academic")),
        ProfileIcon(id: "stethoscope", symbol: "stethoscope", title: L("Medical")),
        ProfileIcon(id: "scale", symbol: "scalemass", title: L("Scale")),
        ProfileIcon(id: "briefcase", symbol: "briefcase", title: L("Business")),
        // Everything else
        ProfileIcon(id: "languages", symbol: "globe", title: L("Languages")),
        ProfileIcon(id: "scissors", symbol: "scissors", title: L("Trim")),
        ProfileIcon(id: "gavel", symbol: "hammer", title: L("Legal")),
        ProfileIcon(id: "heart", symbol: "heart", title: L("Heart")),
        ProfileIcon(id: "zap", symbol: "bolt.fill", title: L("Fast")),
    ]

    static let fallback = ProfileIcon(id: "sparkles", symbol: "sparkles", title: L("Sparkles"))

    static func icon(id: String?) -> ProfileIcon {
        guard let id else { return fallback }
        return all.first { $0.id == id } ?? fallback
    }

    /// The symbol for a stored icon id, or the fallback's.
    static func symbol(for id: String?) -> String { icon(id: id).symbol }

    /// What the built-in profiles start on. A new profile starts on sparkles.
    static func defaultIconID(forProfile profileID: String) -> String {
        switch profileID {
        case "cleanup": return "eraser"
        case "agentPrompt": return "terminal"
        case "email": return "mail"
        // Quotation marks rather than a wand: this is the one entry that
        // leaves the words exactly as they were spoken, and every sparkle in
        // the list means something was changed.
        case RewriteProfile.none.id: return "quote"
        default: return "sparkles"
        }
    }
}
