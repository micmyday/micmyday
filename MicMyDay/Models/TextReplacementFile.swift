import Foundation

/// Word corrections as a file, so they can move to another Mac, survive a
/// reinstall, or be handed to a colleague.
///
/// The file carries what a correction *is* and nothing about where it lived:
/// no identifiers, because those name a row in one Mac's settings and would
/// collide or mean nothing anywhere else.
struct TextReplacementFile: Codable, Equatable {
    /// Says what the file is, so that some other JSON file picked by mistake
    /// is refused rather than read as an empty list.
    static let formatName = "micmyday-corrections"
    static let currentVersion = 1

    struct Entry: Codable, Equatable {
        var spoken: String
        var written: String
        var isEnabled: Bool
    }

    var format: String
    var version: Int
    var corrections: [Entry]
}

enum TextReplacementExchange {
    enum Failure: LocalizedError, Equatable {
        case notACorrectionsFile
        case newerFormat(Int)

        var errorDescription: String? {
            switch self {
            case .notACorrectionsFile:
                return L("That file does not contain MicMyDay corrections.")
            case .newerFormat:
                return L("That file was exported by a newer version of MicMyDay. Update MicMyDay, then import it again.")
            }
        }
    }

    struct Outcome: Equatable {
        var added = 0
        /// Already present under the same Heard text.
        var skipped = 0

        var summary: String {
            switch (added, skipped) {
            case (0, 0): return L("That file contains no corrections.")
            case (0, _): return L("Nothing new: all \(skipped) were already here.")
            case (_, 0): return L("Added \(added).")
            default: return L("Added \(added). Skipped \(skipped) that were already here.")
            }
        }
    }

    /// Rows that were added and never filled in are left out: they are not
    /// corrections yet, and importing one elsewhere would add an empty row.
    static func export(_ rules: [TextReplacement]) throws -> Data {
        let entries = rules
            .filter { !key($0.spoken).isEmpty }
            .map { TextReplacementFile.Entry(spoken: $0.spoken, written: $0.written, isEnabled: $0.isEnabled) }
        let file = TextReplacementFile(
            format: TextReplacementFile.formatName,
            version: TextReplacementFile.currentVersion,
            corrections: entries
        )
        let encoder = JSONEncoder()
        // Readable and stable, because a file like this ends up in a shared
        // folder or a repository and gets compared with its previous version.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    /// Adds what the file has and the list has not.
    ///
    /// **A correction already here wins over the file's.** Two rules for the
    /// same Heard text cannot both apply, and the one on this Mac is the one
    /// somebody chose here; replacing it silently because a file said
    /// otherwise would change their transcripts without telling them.
    private struct Header: Decodable {
        var format: String
        var version: Int
    }

    static func merge(_ data: Data, into rules: [TextReplacement]) throws -> (rules: [TextReplacement], outcome: Outcome) {
        // Check format and version before decoding the full body: a newer
        // version may change the shape of `corrections`, and reporting it as
        // "not a corrections file" would send the user hunting for the wrong
        // problem instead of updating MicMyDay.
        guard let header = try? JSONDecoder().decode(Header.self, from: data),
              header.format == TextReplacementFile.formatName,
              header.version >= 1
        else { throw Failure.notACorrectionsFile }
        // Refused whole rather than read as far as it happens to parse: a
        // later format may mean something by a field this version ignores.
        guard header.version <= TextReplacementFile.currentVersion else {
            throw Failure.newerFormat(header.version)
        }
        guard let file = try? JSONDecoder().decode(TextReplacementFile.self, from: data) else {
            throw Failure.notACorrectionsFile
        }

        var merged = rules
        var present = Set(rules.map { key($0.spoken) })
        var outcome = Outcome()
        for entry in file.corrections {
            let heard = key(entry.spoken)
            guard !heard.isEmpty else { continue }
            guard present.insert(heard).inserted else {
                outcome.skipped += 1
                continue
            }
            merged.append(TextReplacement(spoken: entry.spoken, written: entry.written, isEnabled: entry.isEnabled))
            outcome.added += 1
        }
        return (merged, outcome)
    }

    /// Two Heard texts are the same rule when the engine that applies them
    /// would treat them as the same: it matches without regard to case or
    /// diacritics, so "Svenja" and "svenja" are one correction, not two.
    private static func key(_ spoken: String) -> String {
        spoken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
