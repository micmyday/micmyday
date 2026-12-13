import AVFoundation
import FluidAudio
import XCTest
@testable import MicMyDay

/// The fourth engine on this Mac. Most of what can go wrong with it is not in
/// the model but around it: a setup that forgets which engine it chose, a
/// language sent to a model that was never taught it, a list that offers one.
@MainActor
final class CohereEngineTests: XCTestCase {
    private var suiteName = ""

    private func store(provider: String?, model: String?, language: String? = nil) -> SettingsStore {
        suiteName = "CohereEngine.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        if let provider { defaults.set(provider, forKey: "provider") }
        if let model { defaults.set(model, forKey: "whisperModelID") }
        if let language { defaults.set(language, forKey: "language") }
        return SettingsStore(defaults: defaults, keychain: KeychainStore(service: suiteName))
    }

    override func tearDown() {
        if !suiteName.isEmpty { UserDefaults().removePersistentDomain(forName: suiteName) }
        super.tearDown()
    }

    // MARK: The catalogue

    func testTheModelIsOfferedOnItsOwnEngine() throws {
        let model = try XCTUnwrap(WhisperModelCatalog.model(withID: CohereEngine.modelID))
        XCTAssertEqual(model.engine, .cohere)
        XCTAssertTrue(model.isRecommended)
        XCTAssertEqual(TranscriptionProviderKind.cohere.localEngine, .cohere)
        XCTAssertTrue(TranscriptionProviderKind.cohere.isLocalModel)
        XCTAssertFalse(TranscriptionProviderKind.cohere.requiresAPIKey)
    }

    /// Every local engine needs at least one model, or choosing the engine
    /// opens an empty list with nothing to download.
    func testEveryLocalEngineHasAModel() {
        for provider in TranscriptionProviderKind.allCases {
            guard let engine = provider.localEngine else { continue }
            XCTAssertTrue(WhisperModelCatalog.models.contains { $0.engine == engine }, provider.title)
            XCTAssertNotNil(EngineCatalog.description(for: provider), provider.title)
        }
    }

    func testChoosingTheEngineSelectsItsModel() {
        let settings = store(provider: "parakeet", model: "parakeet-tdt-0.6b-v3-q8_0")
        settings.provider = .cohere
        XCTAssertEqual(settings.whisperModelID, CohereEngine.modelID)
    }

    func testAStoredSetupComesBackAsItWas() {
        let settings = store(provider: "cohere", model: CohereEngine.modelID)
        XCTAssertEqual(settings.provider, .cohere)
        XCTAssertEqual(settings.whisperModelID, CohereEngine.modelID)
        let configuration = settings.transcriptionConfiguration()
        XCTAssertEqual(configuration.provider, .cohere)
        XCTAssertEqual(configuration.model, CohereEngine.modelID)
    }

    /// It does not push a new setup off the engine recommended for this Mac's
    /// language.
    func testItIsNotWhatANewSetupStartsWith() {
        XCTAssertNotEqual(WhisperModelCatalog.defaultModelID, CohereEngine.modelID)
        XCTAssertNotEqual(WhisperModelCatalog.recommendedEngine, .cohere)
    }

    func testItIsRated() {
        let rating = EngineCatalog.assessment(for: .cohere, modelID: CohereEngine.modelID)
        XCTAssertGreaterThan(rating.accuracy, 0)
        XCTAssertGreaterThan(rating.speed, 0)
        XCTAssertEqual(EngineCatalog.assessment(for: .parakeet, modelID: CohereEngine.modelID).accuracy, 0,
                       "a model from another engine must not supply its rating")
    }

    // MARK: Audio stays here

    func testNothingIsSharedSoNothingIsAsked() throws {
        let settings = store(provider: "cohere", model: CohereEngine.modelID)
        XCTAssertNil(try DataSharingRequest.transcription(settings.transcriptionConfiguration()))
        XCTAssertFalse(TranscriptionProviderKind.cohere.supportsStreamingTranscription)
    }

    // MARK: Languages

    /// The list the picker offers and the list the package can send must be
    /// one list. Written out twice because the picker's lives where the
    /// package is not imported.
    func testTheLanguageListIsThePackagesOwn() {
        XCTAssertEqual(
            SpokenLanguageCatalog.cohereLanguageCodes,
            Set(CohereAsrConfig.Language.allCases.map(\.rawValue))
        )
    }

    func testEveryLanguageItKnowsCanBeChosen() {
        let offered = Set(SpokenLanguageCatalog.all.map(\.id))
        XCTAssertTrue(SpokenLanguageCatalog.cohereLanguageCodes.isSubset(of: offered))
    }

    func testAKnownLanguageIsNamedToTheModel() {
        XCTAssertEqual(CohereEngine.language(for: "de"), .german)
        XCTAssertEqual(CohereEngine.language(for: " JA "), .japanese)
        XCTAssertEqual(CohereEngine.language(for: "zh"), .chinese)
    }

    func testAutomaticLetsTheModelDetect() {
        XCTAssertNil(CohereEngine.language(for: ""))
        XCTAssertNil(CohereEngine.language(for: "auto"))
    }

    /// Swedish is in the picker for other engines and not among the fourteen.
    /// Sending a language the model does know instead would have it write
    /// that language whatever was said.
    func testALanguageItWasNeverTaughtIsNotReplacedByAnother() {
        XCTAssertNil(CohereEngine.language(for: "sv"))
        XCTAssertNil(CohereEngine.language(for: "hi"))
    }

    // MARK: Attribution

    func testTheNoticesNameTheModelAndItsLicence() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let notices = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(notices.contains("Cohere Transcribe 2.0 Nano by Cohere"))
        XCTAssertTrue(notices.contains("Apache License, Version 2.0"))
        XCTAssertTrue(notices.contains("https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml"))
    }

    func testSettingsSearchFindsItByName() {
        for query in ["cohere", "cohere transcribe", "nano"] {
            XCTAssertEqual(SettingsSearch.results(for: query).first?.card, "Engine", query)
        }
    }

    // MARK: The model itself

    /// Downloads half a gigabyte, so it runs only when asked:
    /// `TEST_RUNNER_MICMYDAY_DOWNLOAD_COHERE=1 xcodebuild test ...`. It goes
    /// through the same call the Get button makes, and leaves the model
    /// installed.
    func testDownloadsPreparesAndTranscribes() async throws {
        guard ProcessInfo.processInfo.environment["MICMYDAY_DOWNLOAD_COHERE"] == "1" else {
            throw XCTSkip("Set MICMYDAY_DOWNLOAD_COHERE=1 to download the model and run it.")
        }
        if !CohereEngine.isReady {
            var last = 0.0
            try await CohereEngine.downloadAndPrepare { fraction in
                XCTAssertGreaterThanOrEqual(fraction, 0)
                XCTAssertLessThanOrEqual(fraction, 1)
                last = fraction
            }
            XCTAssertEqual(last, 1, accuracy: 0.001)
        }
        XCTAssertTrue(CohereEngine.isReady)
        XCTAssertTrue(WhisperModelManager.isInstalled(modelID: CohereEngine.modelID))
        try await assertTranscribesSynthesizedSpeech()
    }

    func testTranscribesSynthesizedSpeech() async throws {
        guard CohereEngine.isReady else {
            throw XCTSkip("Cohere Transcribe is not downloaded; skipping local inference test.")
        }
        try await assertTranscribesSynthesizedSpeech()
    }

    private func assertTranscribesSynthesizedSpeech() async throws {
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("micmyday-say-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        // A named voice, for the reason given in WhisperCppTranscriberTests:
        // a default voice that is not downloaded synthesizes silence.
        say.arguments = [
            "-v", "Albert",
            "-o", audioURL.path,
            "--data-format=LEI16@22050",
            "The quick brown fox jumps over the lazy dog.",
        ]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)
        let spokenSeconds = Double(try AVAudioFile(forReading: audioURL).length) / 22_050
        guard spokenSeconds > 0.5 else {
            throw XCTSkip("macOS synthesized no audio; the voice is probably not downloaded.")
        }

        let settings = store(provider: "cohere", model: CohereEngine.modelID)
        for language in ["", "en"] {
            settings.language = language
            let transcript = try await TranscriptionService.transcribe(
                audioURL: audioURL,
                configuration: settings.transcriptionConfiguration()
            )
            // Not the whole sentence. Albert is the one voice every Mac has,
            // and an odd one: this model hears its first three words as
            // "Think we've grown", through FluidAudio's own tool as well as
            // through MicMyDay. The six words it does hear are what shows the
            // engine was given the audio and transcribed it.
            XCTAssertTrue(
                transcript.lowercased().contains("fox jumps over the lazy dog"),
                "Unexpected transcript with language '\(language)': \(transcript)"
            )
        }
    }
}
