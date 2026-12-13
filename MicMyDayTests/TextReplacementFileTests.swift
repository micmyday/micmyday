import XCTest
@testable import MicMyDay

final class TextReplacementFileTests: XCTestCase {
    private let rules = [
        TextReplacement(spoken: "Cooper Netties", written: "Kubernetes"),
        TextReplacement(spoken: "Svenya", written: "Svenja", isEnabled: false),
    ]

    func testAnExportComesBackAsTheSameCorrections() throws {
        let data = try TextReplacementExchange.export(rules)
        let (merged, outcome) = try TextReplacementExchange.merge(data, into: [])
        XCTAssertEqual(outcome, .init(added: 2, skipped: 0))
        XCTAssertEqual(merged.map(\.spoken), ["Cooper Netties", "Svenya"])
        XCTAssertEqual(merged.map(\.written), ["Kubernetes", "Svenja"])
        // A parked rule stays parked on the other Mac.
        XCTAssertEqual(merged.map(\.isEnabled), [true, false])
    }

    /// Identifiers name a row in one Mac's settings. Carried across, the same
    /// file imported twice would produce two rows SwiftUI cannot tell apart.
    func testTheFileCarriesNoIdentifiers() throws {
        let text = String(decoding: try TextReplacementExchange.export(rules), as: UTF8.self)
        XCTAssertFalse(text.contains(rules[0].id.uuidString))
        XCTAssertFalse(text.contains("\"id\""))
    }

    /// Two rules for the same Heard text cannot both apply, and the one chosen
    /// on this Mac must not be replaced because a file said otherwise.
    func testACorrectionAlreadyHereWinsOverTheFile() throws {
        let mine = [TextReplacement(spoken: "svenya", written: "Svenia")]
        let data = try TextReplacementExchange.export(rules)
        let (merged, outcome) = try TextReplacementExchange.merge(data, into: mine)
        XCTAssertEqual(outcome, .init(added: 1, skipped: 1))
        XCTAssertEqual(merged.first { $0.spoken.lowercased() == "svenya" }?.written, "Svenia")
        XCTAssertEqual(merged.count, 2)
    }

    /// The engine matches without regard to case or accents, so these are the
    /// same rule to it and must be the same rule here.
    func testHeardTextIsComparedTheWayTheEngineMatchesIt() throws {
        let file = [TextReplacement(spoken: "  CAFÉ latte ", written: "Café Latte")]
        let mine = [TextReplacement(spoken: "cafe latte", written: "café latte")]
        let (merged, outcome) = try TextReplacementExchange.merge(try TextReplacementExchange.export(file), into: mine)
        XCTAssertEqual(outcome, .init(added: 0, skipped: 1))
        XCTAssertEqual(merged, mine)
    }

    func testImportingTheSameFileTwiceAddsNothingTheSecondTime() throws {
        let data = try TextReplacementExchange.export(rules)
        let first = try TextReplacementExchange.merge(data, into: []).rules
        let (second, outcome) = try TextReplacementExchange.merge(data, into: first)
        XCTAssertEqual(outcome, .init(added: 0, skipped: 2))
        XCTAssertEqual(second, first)
    }

    func testRowsNeverFilledInAreNotExported() throws {
        let withBlank = rules + [TextReplacement(), TextReplacement(spoken: "   ", written: "x")]
        let (merged, _) = try TextReplacementExchange.merge(try TextReplacementExchange.export(withBlank), into: [])
        XCTAssertEqual(merged.count, 2)
    }

    /// Some other JSON file picked by mistake must be refused, not read as an
    /// empty list of corrections and reported as a successful import.
    func testAnotherKindOfFileIsRefused() {
        for text in [
            "[]", "{}", "not json",
            #"{"format":"something-else","version":1,"corrections":[]}"#,
            #"{"format":"micmyday-corrections","version":0,"corrections":[]}"#,
        ] {
            XCTAssertThrowsError(try TextReplacementExchange.merge(Data(text.utf8), into: rules), text) { error in
                XCTAssertEqual(error as? TextReplacementExchange.Failure, .notACorrectionsFile)
            }
        }
    }

    /// A later format may mean something by a field this version ignores — or
    /// even change the entry layout — so the file is refused whole with
    /// `.newerFormat` rather than half-read or misreported as another file type.
    func testAFileFromANewerVersionIsRefusedAndNothingIsChanged() {
        for newer in [
            #"{"format":"micmyday-corrections","version":2,"corrections":[{"spoken":"a","written":"b","isEnabled":true}]}"#,
            #"{"format":"micmyday-corrections","version":2,"entries":[{"heard":"a","written":"b"}]}"#,
        ] {
            XCTAssertThrowsError(try TextReplacementExchange.merge(Data(newer.utf8), into: rules), newer) { error in
                XCTAssertEqual(error as? TextReplacementExchange.Failure, .newerFormat(2))
            }
        }
    }

    func testTheSummarySaysWhatHappened() {
        XCTAssertEqual(TextReplacementExchange.Outcome(added: 3, skipped: 0).summary, "Added 3.")
        XCTAssertEqual(TextReplacementExchange.Outcome(added: 3, skipped: 2).summary, "Added 3. Skipped 2 that were already here.")
        XCTAssertEqual(TextReplacementExchange.Outcome(added: 0, skipped: 2).summary, "Nothing new: all 2 were already here.")
        XCTAssertEqual(TextReplacementExchange.Outcome().summary, "That file contains no corrections.")
    }
}
