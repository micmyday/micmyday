import XCTest
@testable import MicMyDay

/// Parakeet Ultra is the first model whose file MicMyDay converts and hosts
/// itself, and it is offered beside a default it has not replaced. Both of
/// those are easy to undo by accident when the list is next reordered.
@MainActor
final class ParakeetUltraTests: XCTestCase {
    private let ultra = "parakeet-ultra-q8_0"
    private let v3 = "parakeet-tdt-0.6b-v3-q8_0"

    func testItIsDownloadedFromMicMyDaysOwnConversion() throws {
        let model = try XCTUnwrap(WhisperModelCatalog.model(withID: ultra))
        XCTAssertEqual(
            model.downloadURL.absoluteString,
            "https://huggingface.co/micmyday/parakeet-ultra-ggml/resolve/main/ggml-parakeet-ultra-q8_0.bin"
        )
    }

    /// ggml-org has no Ultra file, so sending v3 to the new place or Ultra to
    /// the old one is a download that fails for everybody.
    func testV3StillComesFromWhereItAlwaysDid() throws {
        for id in [v3, "parakeet-tdt-0.6b-v3-f16"] {
            let model = try XCTUnwrap(WhisperModelCatalog.model(withID: id))
            XCTAssertEqual(
                model.downloadURL.absoluteString,
                "https://huggingface.co/ggml-org/parakeet-GGUF/resolve/main/\(model.fileName)"
            )
        }
    }

    func testItRunsOnTheParakeetEngineAndIsShownWithoutExpandingTheList() throws {
        let model = try XCTUnwrap(WhisperModelCatalog.model(withID: ultra))
        XCTAssertEqual(model.engine, .parakeet)
        XCTAssertTrue(model.isRecommended)
        XCTAssertFalse(model.englishOnly)
    }

    /// The first recommended model of an engine is what a new setup gets, and
    /// what choosing the engine falls back to.
    func testANewSetupStillGetsV3() {
        let first = WhisperModelCatalog.models.first { $0.engine == .parakeet && $0.isRecommended }
        XCTAssertEqual(first?.id, v3)

        let suite = "ParakeetUltra.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set("localWhisper", forKey: "provider")
        defaults.set("base", forKey: "whisperModelID")
        let settings = SettingsStore(defaults: defaults, keychain: KeychainStore(service: suite))
        settings.provider = .parakeet
        XCTAssertEqual(settings.whisperModelID, v3)
    }

    func testChoosingItSurvivesARestart() {
        let suite = "ParakeetUltra.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set("parakeet", forKey: "provider")
        defaults.set(ultra, forKey: "whisperModelID")
        let settings = SettingsStore(defaults: defaults, keychain: KeychainStore(service: suite))
        XCTAssertEqual(settings.provider, .parakeet)
        XCTAssertEqual(settings.whisperModelID, ultra)
    }

    /// A model the catalogue offers and the rating table has never heard of
    /// shows blank meters, which reads as "this one is bad".
    func testItIsRatedAndNotAboveTheModelItWasTrainedFrom() {
        let rating = EngineCatalog.assessment(for: .parakeet, modelID: ultra)
        let base = EngineCatalog.assessment(for: .parakeet, modelID: v3)
        XCTAssertGreaterThan(rating.accuracy, 0)
        XCTAssertEqual(rating.accuracy, base.accuracy)
        XCTAssertEqual(rating.speed, base.speed)
    }

    /// Somebody who has read about the model types its name, and the name is
    /// on a row inside a card, where search does not look by itself.
    func testSettingsSearchFindsItByName() {
        for query in ["parakeet ultra", "ultra", "parakeet"] {
            XCTAssertEqual(SettingsSearch.results(for: query).first?.card, "Engine", query)
        }
    }

    /// The weights are CC BY 4.0: naming their maker and saying what was
    /// changed is the condition for shipping them at all.
    func testTheNoticesNameItsMakerAndWhatWasChanged() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let notices = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(notices.contains("Parakeet Ultra by Moondream"))
        XCTAssertTrue(notices.contains("https://huggingface.co/moondream/parakeet-ultra"))
        XCTAssertTrue(notices.contains("https://huggingface.co/\(WhisperModelCatalog.parakeetUltraRepository)"))
        XCTAssertTrue(notices.contains("quantizes the weights to 8 bits"))
    }
}
