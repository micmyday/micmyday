import XCTest
@testable import MicMyDay

/// The interface is written in English and shown in other languages.
///
/// What is tested here is the part that is true whatever the translations
/// say: that English is still exactly the text in the code, and that names
/// which are stored or searched for keep working when what is shown for them
/// is in another language. The translations themselves are checked in
/// `TranslationTableTests`.
@MainActor
final class LocalizationTests: XCTestCase {
    // MARK: English is what it was

    /// The tests run in English, and in English a text must come back exactly
    /// as it is written in the code: nothing may depend on a table existing.
    func testEnglishIsTheTextInTheCode() {
        XCTAssertEqual(L("Cancel"), "Cancel")
        XCTAssertEqual(L(key: "Corrections"), "Corrections")
        XCTAssertEqual(L("Added \(3)."), "Added 3.")
        XCTAssertEqual(L(key: "a text no table has ever heard of"), "a text no table has ever heard of")
    }

    /// A code is not an amount. Written as a number it would be given
    /// thousands separators: "macOS error -25,300".
    func testAnErrorCodeIsNotPunctuatedLikeAnAmount() {
        let message = HotKeyRegistrationError.registrationFailed(-9878).errorDescription ?? ""
        XCTAssertTrue(message.contains("-9878"), message)
    }

    // MARK: Names that are stored

    /// A built-in profile is stored under its name. One that was never
    /// renamed follows the interface's language; one that was is left alone.
    func testOnlyAnUntouchedBuiltInProfileIsRenamed() {
        let untouched = RewriteProfile(id: "cleanup", name: "Clean up dictation", builtin: true)
        XCTAssertEqual(untouched.inInterfaceLanguage.name, L("Clean up dictation"))

        let renamed = RewriteProfile(id: "cleanup", name: "Tidy", builtin: true)
        XCTAssertEqual(renamed.inInterfaceLanguage, renamed)

        let own = RewriteProfile(id: "custom-1", name: "Clean up dictation", builtin: false)
        XCTAssertEqual(own.inInterfaceLanguage, own)
    }

    func testTheEnglishNamesAreTheOnesTheBuiltInsCarry() {
        for profile in RewriteProfile.builtins {
            XCTAssertEqual(RewriteProfile.englishBuiltinNames[profile.id].map { L(key: $0) }, profile.name, profile.id)
        }
    }

    // MARK: Search

    private let german = [
        "Microphone": "Mikrofon",
        "lower volume": "leiser stellen",
        "Corrections": "Korrekturen",
        "dark mode": "dunkelmodus",
    ]

    func testSearchFindsACardByWhatItIsCalledInTheInterfacesLanguage() {
        let translate: (String) -> String = { self.german[$0] ?? $0 }
        XCTAssertEqual(SettingsSearch.results(for: "mikrofon", translate: translate).first?.card, "Microphone")
        XCTAssertEqual(SettingsSearch.results(for: "Korrekturen", translate: translate).first?.card, "Corrections")
        XCTAssertEqual(SettingsSearch.results(for: "leiser", translate: translate).first?.card, "Microphone")
        XCTAssertEqual(SettingsSearch.results(for: "dunkelmodus", translate: translate).first?.card, "Theme")
    }

    /// The documentation is in English, and so is most of what anybody finds
    /// when they look a setting up.
    func testTheEnglishWordStillFindsItInAnotherLanguage() {
        let translate: (String) -> String = { self.german[$0] ?? $0 }
        XCTAssertEqual(SettingsSearch.results(for: "microphone", translate: translate).first?.card, "Microphone")
        XCTAssertEqual(SettingsSearch.results(for: "ducking", translate: translate).first?.card, "Microphone")
    }

    /// Chinese and Japanese say in two characters what English says in a word.
    func testTwoCharactersAreEnoughWhereWordsAreNotSpaced() {
        let translate: (String) -> String = { ["dark mode": "深色模式"][$0] ?? $0 }
        XCTAssertEqual(SettingsSearch.results(for: "模式", translate: translate).first?.card, "Theme")
    }
}
