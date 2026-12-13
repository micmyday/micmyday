import CoreML
import FluidAudio
import Foundation
import OSLog

/// Cohere Transcribe 2 Nano, run as Core ML by the FluidAudio package.
///
/// Here for the languages the other fast engine cannot hear. Parakeet knows
/// 25 European languages and nothing else; this knows fourteen, among them
/// Chinese, Japanese, Korean, Vietnamese and Arabic, in a download of about
/// Parakeet's size. It takes a finished recording, as Whisper and Parakeet
/// do. It is not a live stream like Nemotron.
enum CohereEngine {
    private static let logger = Logger(subsystem: "com.micmyday.app", category: "Cohere")

    static let modelID = "cohere-transcribe-2-nano"

    /// Which of Cohere's checkpoints the files are. The package runs three of
    /// them under the same file names, and checks the loaded decoder against
    /// this rather than decode one model with another's prompt.
    fileprivate static let checkpoint = CohereAsrConfig.Model.transcribe2Nano

    /// The package's own cache root, shared with Nemotron, so its downloader
    /// and our bookkeeping can never disagree about where the models live.
    nonisolated private static var modelsRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio/Models", isDirectory: true)
    }

    nonisolated static var directory: URL {
        modelsRoot.appendingPathComponent(checkpoint.repo.folderName, isDirectory: true)
    }

    /// Written only after the download finished AND the models loaded once.
    /// The first Core ML load compiles for this specific Mac, and doing that
    /// during a dictation is what the preparation step exists to prevent.
    nonisolated private static var preparedMarker: URL {
        directory.appendingPathComponent(".micmyday-prepared")
    }

    /// Names what was prepared, so a build that moves to another checkpoint
    /// or another decoder cannot trust a marker left by this one.
    nonisolated private static let preparedStamp = "\(CohereAsrConfig.Model.transcribe2Nano.rawValue)|q8|decoder-v3"

    nonisolated static var isReady: Bool {
        (try? String(contentsOf: preparedMarker, encoding: .utf8)) == preparedStamp
    }

    /// The language to tell the model, or nil to let it work the language out
    /// from the audio.
    ///
    /// Nil is also the answer for a language the model was never trained on.
    /// There is nothing right to send for one: naming a language it does know
    /// would have it write that language whatever was said. The Engine pane
    /// says so when such a language is chosen.
    nonisolated static func language(for code: String) -> CohereAsrConfig.Language? {
        CohereAsrConfig.Language(rawValue: code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Downloads the model and loads it once.
    ///
    /// `progress` runs on the main actor. The network occupies 0 to 0.9 and
    /// the stretch to 1 is the first load, whose length Core ML does not
    /// report.
    static func downloadAndPrepare(progress: @escaping @MainActor (Double) -> Void) async throws {
        // A directory without the marker is a failed or cancelled earlier
        // attempt. It is invisible to the model list, so nothing can delete
        // it from there, and retrying on top of it would trust whatever it
        // holds. Start clean instead.
        if !isReady, FileManager.default.fileExists(atPath: directory.path) {
            await delete()
        }
        try await ModelHub.download(checkpoint.repo, to: modelsRoot) { snapshot in
            // This call reports its download in the first half of its scale
            // and keeps the second half for a compile step it does not run.
            let network = min(1, max(0, snapshot.fractionCompleted * 2))
            Task { @MainActor in progress(network * 0.9) }
        }
        try Task.checkCancellation()
        await MainActor.run { progress(0.93) }

        // Loaded and kept: unlike Nemotron's managers, these models hold no
        // state between recordings, so the load that compiles them is also
        // the one the first dictation uses.
        _ = try await CohereModelStore.shared.models()

        // A cancelled preparation must not report a ready model: the marker
        // is the last thing written, and only on an uncancelled run.
        try Task.checkCancellation()
        try Data(preparedStamp.utf8).write(to: preparedMarker)
        await MainActor.run { progress(1) }
        logger.info("Cohere Transcribe downloaded and prepared")
    }

    /// Loads the models ahead of the first dictation. Safe to call again.
    static func preload() async throws {
        _ = try await CohereModelStore.shared.models()
    }

    static func delete() async {
        await CohereModelStore.shared.unload()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Transcribes a finished recording of any length.
    ///
    /// The model takes 35 seconds at a time; the package cuts longer audio
    /// into overlapping windows and joins the text where they agree.
    static func transcribe(fileURL: URL, language: String) async throws -> String {
        guard isReady else {
            throw TranscriptionError.invalidConfiguration(
                L("The selected local model is not downloaded. Download it in Settings → Transcription.")
            )
        }
        let samples = try WhisperCppTranscriber.monoSamples16kHz(from: fileURL)
        guard !samples.isEmpty else { throw TranscriptionError.emptyResponse }

        let models = try await CohereModelStore.shared.models()
        let result = try await CoherePipeline().transcribeLong(
            audio: samples,
            models: models,
            language: Self.language(for: language),
            // As spoken. MicMyDay has its own setting for removing filler
            // words, with a list the user edits; a second, hidden clean-up
            // inside the model would take words out that the list keeps.
            transcriptMode: .verbatim,
            // A stretch of digital silence gives this kind of model nothing
            // to anchor on, and it writes a plausible sentence anyway.
            skipSilentWindows: true
        )
        if result.cappedWindows > 0 {
            // Speech dense enough to fill the decoder's budget for a window
            // loses the end of that window. Rare, and worth being able to see.
            logger.warning("Cohere ran out of room in \(result.cappedWindows) window(s); some words may be missing")
        }
        return TranscriptCleaner.collapsingRepetitionLoops(
            result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

/// Keeps the loaded models between dictations.
///
/// Loading reads half a gigabyte and hands it to the Neural Engine. Done once
/// and kept, a dictation starts transcribing at once; done per recording, each
/// one would wait for it.
actor CohereModelStore {
    static let shared = CohereModelStore()

    /// One load, shared by everyone who asks while it runs: selecting the
    /// model and starting to dictate at the same moment must not read the
    /// files twice.
    private var loading: Task<CoherePipeline.LoadedModels, Error>?

    func models() async throws -> CoherePipeline.LoadedModels {
        if let loading { return try await loading.value }
        let directory = CohereEngine.directory
        let task = Task {
            try await CoherePipeline.loadModels(
                encoderDir: directory,
                decoderDir: directory,
                vocabDir: directory,
                model: CohereEngine.checkpoint
            )
        }
        loading = task
        do {
            return try await task.value
        } catch {
            // A failed load is not kept, or deleting and downloading again,
            // the documented repair, would keep failing with the old error.
            if loading == task { loading = nil }
            throw error
        }
    }

    func unload() {
        loading?.cancel()
        loading = nil
    }
}
