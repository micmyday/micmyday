import XCTest
@testable import MicMyDay

/// The five translations, as the build compiled them.
///
/// Nobody here reads all five languages, so these tests look for the mistakes
/// that can be found without reading: a language that was left out of the
/// build, a text one language has and another has not, and a translation that
/// lost or gained a placeholder, which is the one mistake in a translation
/// that crashes the app instead of merely reading badly.
@MainActor
final class TranslationTableTests: XCTestCase {
    private let languages = ["de", "fr", "es", "zh-Hans", "ja"]

    /// One language's texts as the build compiled them.
    private func table(_ language: String, named name: String = "Localizable") throws -> [String: String] {
        let folder = try XCTUnwrap(
            Bundle.main.path(forResource: language, ofType: "lproj"),
            "\(language) is not in the built app"
        )
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).strings")
        let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], "\(language) has no \(name) table")
        return table
    }

    /// The placeholders of a format string: which argument each one takes and
    /// what kind of value it prints. "%2$@ of %1$lld" and "%lld of %@" take
    /// the same two arguments.
    static func placeholders(in text: String) -> [String] {
        let pattern = #"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?((?:ll|l|h)?[@dDuUxXfFeEgGcCsS])"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let source = text.replacingOccurrences(of: "%%", with: "")
        let range = NSRange(source.startIndex..., in: source)
        var found: [String] = []
        var next = 1
        for match in regex.matches(in: source, range: range) {
            let kind = String(source[Range(match.range(at: 2), in: source)!])
            if let position = Range(match.range(at: 1), in: source) {
                found.append("\(source[position]):\(kind)")
            } else {
                found.append("\(next):\(kind)")
                next += 1
            }
        }
        return found.sorted()
    }

    func testEveryLanguageIsInTheBuiltApp() throws {
        for language in languages {
            XCTAssertFalse(try table(language).isEmpty, language)
        }
    }

    func testEveryLanguageHasTheSameTexts() throws {
        let reference = Set(try table("de").keys)
        XCTAssertGreaterThan(reference.count, 900, "the catalogue looks far too small")
        for language in languages.dropFirst() {
            let keys = Set(try table(language).keys)
            let missing = reference.subtracting(keys).sorted().prefix(5)
            let extra = keys.subtracting(reference).sorted().prefix(5)
            XCTAssertTrue(missing.isEmpty, "\(language) lacks: \(missing)")
            XCTAssertTrue(extra.isEmpty, "\(language) has and German has not: \(extra)")
        }
    }

    func testNoTranslationChangesWhatATextIsFilledInWith() throws {
        for language in languages {
            for (key, value) in try table(language) {
                XCTAssertEqual(
                    Self.placeholders(in: value), Self.placeholders(in: key),
                    "\(language): “\(key)” became “\(value)”"
                )
            }
        }
    }

    func testNoTranslationIsEmpty() throws {
        for language in languages {
            for (key, value) in try table(language) {
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "\(language): nothing for “\(key)”")
            }
        }
    }

    func testThePlaceholderReaderReadsWhatItShould() {
        XCTAssertEqual(Self.placeholders(in: "Get %lld MB"), ["1:lld"])
        XCTAssertEqual(Self.placeholders(in: "%2$@ von %1$lld"), ["1:lld", "2:@"])
        XCTAssertEqual(Self.placeholders(in: "%lld of %@"), ["1:lld", "2:@"])
        XCTAssertEqual(Self.placeholders(in: "100%% sure, %.1f GB"), ["1:f"])
        XCTAssertEqual(Self.placeholders(in: "nothing here"), [])
    }

    /// Spot checks of words whose translation is not in doubt, so that a
    /// table shuffled against its keys cannot pass the tests above.
    func testAFewWordsSayWhatTheyShould() throws {
        XCTAssertEqual(try table("de")["Cancel"], "Abbrechen")
        XCTAssertEqual(try table("fr")["Cancel"], "Annuler")
        XCTAssertEqual(try table("es")["Cancel"], "Cancelar")
        XCTAssertEqual(try table("zh-Hans")["Cancel"], "取消")
        XCTAssertEqual(try table("ja")["Cancel"], "キャンセル")
    }

    /// A shortcut is stored with its key named in English and shown with the
    /// key named in the interface's language. Every key that has a name needs
    /// one in every language, and a modifier must keep its symbol, which is
    /// what is printed on the key.
    func testEveryNamedKeyHasANameInEveryLanguage() throws {
        for language in languages {
            let names = try table(language)
            for key in KeyboardShortcut.namedKeys {
                let name = try XCTUnwrap(names[key], "\(language) has no name for the key “\(key)”")
                for symbol in ["⌘", "⇧", "⌥", "⌃"] where key.contains(symbol) {
                    XCTAssertTrue(name.contains(symbol), "\(language): “\(key)” became “\(name)”")
                }
            }
        }
        XCTAssertEqual(try table("de")["Right ⇧"], "Rechte ⇧")
        XCTAssertEqual(try table("de")["Space"], "Leertaste")
        XCTAssertEqual(try table("ja")["Left ⌘"], "左⌘")
    }

    /// macOS shows these sentences itself, in its own dialogs, when it asks
    /// for a permission. They live in a table of their own.
    func testThePermissionQuestionsAreTranslated() throws {
        for language in languages {
            let questions = try table(language, named: "InfoPlist")
            for key in ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "NSLocalNetworkUsageDescription"] {
                let text = try XCTUnwrap(questions[key], "\(language) \(key)")
                XCTAssertTrue(text.contains("MicMyDay"), "\(language) \(key): \(text)")
            }
        }
    }

    /// Strings compiled only into the Mac App Store edition are not seen by
    /// Xcode's extractor when building the direct edition, so they are kept
    /// manually and verified here against every language.
    func testTheAppStoreEditionStringsAreTranslated() throws {
        let storeKeys = [
            "Mac App Store",
            "See how this copy of MicMyDay is licensed and updated.",
            "This copy is from the Mac App Store. It needs no licence key, and updates arrive through the App Store.",
        ]
        for language in languages {
            let strings = try table(language)
            for key in storeKeys {
                let value = try XCTUnwrap(strings[key], "\(language) lacks App Store string “\(key)”")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language): \(key)")
            }
        }
    }
}
