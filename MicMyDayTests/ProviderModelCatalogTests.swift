import XCTest
@testable import MicMyDay

final class ProviderModelCatalogTests: XCTestCase {
    /// OpenAI lists its realtime speech models beside the ones that take a
    /// finished recording, and their names pass any test for "transcribe" or
    /// "whisper". They are refused at /audio/transcriptions, so offering one
    /// hands the user a model that fails on the first dictation.
    func testRealtimeOnlySpeechModelsAreNotOfferedForFileTranscription() {
        let listed = [
            "gpt-6-luna", "gpt-transcribe", "gpt-live-transcribe", "gpt-realtime-whisper",
            "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1", "text-embedding-3-small",
        ]
        XCTAssertEqual(ProviderModelCatalog.transcriptionModels(in: listed), [
            "gpt-transcribe", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1",
        ])
    }

    /// The realtime words are matched as words. A custom server names its
    /// models however it likes, and one that merely contains the letters is
    /// not a realtime model.
    func testAModelWhoseNameOnlyContainsTheLettersIsKept() {
        let listed = ["olive-whisper", "whisper-large-v3", "delivery-transcribe"]
        XCTAssertEqual(ProviderModelCatalog.transcriptionModels(in: listed), listed)
    }

    func testAListWithNothingRecognisableIsReturnedWholeRatherThanEmpty() {
        XCTAssertEqual(ProviderModelCatalog.transcriptionModels(in: ["my-speech-model"]), ["my-speech-model"])
    }
}
