import XCTest
@testable import MicMyDay

/// The language of the interface is chosen in the app, in Settings → General.
/// What the picker really does is write the list macOS reads when the app
/// starts, so that is what is tested: the list, and what it is read back as.
@MainActor
final class InterfaceLanguageTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "InterfaceLanguage.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func store() -> SettingsStore {
        SettingsStore(defaults: defaults, keychain: KeychainStore(service: suiteName))
    }

    /// What this app's own settings hold under the key, leaving out what the
    /// Mac as a whole has there.
    private var writtenLanguages: [String]? {
        defaults.persistentDomain(forName: suiteName)?[InterfaceLanguage.defaultsKey] as? [String]
    }

    func testANewSetupFollowsTheMacAndWritesNothing() {
        let settings = store()
        XCTAssertEqual(settings.interfaceLanguage, .system)
        XCTAssertNil(writtenLanguages)
    }

    func testChoosingALanguageWritesTheListMacOSReadsAtLaunch() {
        let settings = store()
        settings.interfaceLanguage = .german
        XCTAssertEqual(writtenLanguages, ["de"])
        settings.interfaceLanguage = .chinese
        XCTAssertEqual(writtenLanguages, ["zh-Hans"])
    }

    func testGoingBackToTheMacsLanguageTakesTheListAwayAgain() {
        let settings = store()
        settings.interfaceLanguage = .japanese
        settings.interfaceLanguage = .system
        XCTAssertNil(writtenLanguages, "a list left behind would keep the app in Japanese")
    }

    func testTheChoiceIsStillThereAfterARestart() {
        store().interfaceLanguage = .french
        let relaunched = store()
        XCTAssertEqual(relaunched.interfaceLanguage, .french)
        XCTAssertEqual(relaunched.interfaceLanguageAtLaunch, .french)
    }

    /// The language on screen is the one chosen when the app started. A
    /// different choice since then is what the Restart row is shown for.
    func testAChangeIsKnownToBeWaitingForARestart() {
        let settings = store()
        settings.interfaceLanguage = .spanish
        XCTAssertEqual(settings.interfaceLanguageAtLaunch, .system)
        XCTAssertNotEqual(settings.interfaceLanguage, settings.interfaceLanguageAtLaunch)
        settings.interfaceLanguage = .system
        XCTAssertEqual(settings.interfaceLanguage, settings.interfaceLanguageAtLaunch)
    }

    /// System Settings can give MicMyDay a language too. It writes the same
    /// key, with a region attached.
    func testAListWrittenBySystemSettingsIsReadAsTheSameChoice() {
        XCTAssertEqual(InterfaceLanguage.chosen(in: nil), .system)
        XCTAssertEqual(InterfaceLanguage.chosen(in: []), .system)
        XCTAssertEqual(InterfaceLanguage.chosen(in: ["de-DE", "en-US"]), .german)
        XCTAssertEqual(InterfaceLanguage.chosen(in: ["en-GB"]), .english)
        XCTAssertEqual(InterfaceLanguage.chosen(in: ["zh-Hans-CN"]), .chinese)
        XCTAssertEqual(InterfaceLanguage.chosen(in: ["ja"]), .japanese)
    }

    /// Traditional Chinese and Swedish are languages the interface does not
    /// come in. Showing them as Simplified Chinese or as anything else chosen
    /// would be showing a choice nobody made.
    func testALanguageTheInterfaceDoesNotComeInIsNotMistakenForOneItDoes() {
        XCTAssertEqual(InterfaceLanguage.chosen(in: ["zh-Hant-TW"]), .system)
        XCTAssertEqual(InterfaceLanguage.chosen(in: ["sv-SE"]), .system)
    }

    func testEveryLanguageOfferedIsInTheBuiltApp() {
        for language in InterfaceLanguage.allCases where language != .system {
            XCTAssertNotNil(
                Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
                "\(language.title) is offered and the app has no such language"
            )
        }
    }

    /// Somebody who cannot read the language the interface is in has to find
    /// their own in this list.
    func testALanguageIsListedUnderItsOwnName() {
        XCTAssertEqual(InterfaceLanguage.german.title, "Deutsch")
        XCTAssertEqual(InterfaceLanguage.french.title, "Français")
        XCTAssertEqual(InterfaceLanguage.spanish.title, "Español")
        XCTAssertEqual(InterfaceLanguage.chinese.title, "简体中文")
        XCTAssertEqual(InterfaceLanguage.japanese.title, "日本語")
        XCTAssertEqual(InterfaceLanguage.english.title, "English")
    }

    func testSearchFindsTheSettingAndLeavesLanguageNamesToTheSpokenLanguage() {
        for query in ["interface language", "app language", "change language"] {
            XCTAssertEqual(SettingsSearch.results(for: query).first?.card, "Interface language", query)
        }
        // A language's name is what somebody types to set what they dictate in.
        XCTAssertEqual(SettingsSearch.results(for: "deutsch").first?.card, "Language")
        XCTAssertEqual(SettingsSearch.results(for: "language").first?.card, "Language")
    }
}
