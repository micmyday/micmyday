import Foundation

/// Google's /models resource does not expose input/output modalities. Keep
/// exact, documented audio-to-text IDs here, then intersect with the live list.
/// Do not guess from "audio", "flash", or generateContent: those also match
/// speech generation, image models, and models needing a different transport.
/// Sources (checked 2026-09-08):
/// https://ai.google.dev/api/models
/// https://ai.google.dev/gemini-api/docs/models/{model-id}
/// https://ai.google.dev/gemini-api/docs/interactions-overview
/// gemini-transcribe-1 was added on 2026-12-11 from its model page and the
/// API changelog entry of 2026-12-10, which describe it as a drop-in upgrade
/// from gemini-3.5-transcribe on the same request. It has not been dictated
/// into from this app yet.
/// The three Gemini 4 models were added the same day: each model page lists
/// audio among its inputs, and the Interactions overview lists all three among
/// the models that transport serves. Nothing was removed. Google has since
/// deprecated 2.5 Flash and 2.5 Pro and answers them with other models, but
/// somebody may have one selected, and a name missing from here stops their
/// dictation with "choose a supported model" rather than letting it be served.
enum GeminiModelCatalog {
    struct Model: Identifiable {
        let id: String
        let title: String
    }

    static let defaultModelID = "gemini-3.5-transcribe"

    /// The dedicated speech models. They take a transcription configuration
    /// (language, vocabulary, verbatim mode) where the multimodal models take
    /// a written instruction, so whatever builds or describes a request has to
    /// know which kind it is holding. Asked of this set rather than by
    /// comparing with the default: once there are two such models, a
    /// comparison with the default sends the other one down the multimodal
    /// path, with a prompt it was never meant to be given.
    static let speechModelIDs: Set<String> = [defaultModelID, "gemini-transcribe-1"]

    static func isSpeechModel(_ id: String) -> Bool {
        speechModelIDs.contains(id)
    }

    static let models: [Model] = [
        Model(id: defaultModelID, title: L("Gemini 3.5 Transcribe")),
        // Second rather than first, although it is the newer model. The first
        // entry an account offers is what a stored selection falls back to
        // when its own model disappears, and the default stays the model the
        // ratings were written against until this one has been used for real.
        Model(id: "gemini-transcribe-1", title: L("Gemini Transcribe 1")),
        // Lightest first, by Google's own account of them: Hydrogen for speed
        // and efficiency, Neon as the faster of the two large ones, Carbon as
        // the strongest. A general model is only transcribing here, so the
        // lightest one that can is the one to reach for.
        Model(id: "gemini-4-hydrogen", title: L("Gemini 4 Hydrogen")),
        Model(id: "gemini-4-neon", title: L("Gemini 4 Neon")),
        Model(id: "gemini-4-carbon", title: L("Gemini 4 Carbon")),
        Model(id: "gemini-3.5-flash-lite", title: L("Gemini 3.5 Flash-Lite")),
        Model(id: "gemini-3.8-flash", title: L("Gemini 3.8 Flash")),
        Model(id: "gemini-3.7-flash", title: L("Gemini 3.7 Flash")),
        Model(id: "gemini-3.6-flash", title: L("Gemini 3.6 Flash")),
        Model(id: "gemini-3.5-flash", title: L("Gemini 3.5 Flash")),
        Model(id: "gemini-3.1-flash-lite", title: L("Gemini 3.1 Flash-Lite")),
        Model(id: "gemini-3.1-pro-preview", title: L("Gemini 3.1 Pro Preview")),
        Model(id: "gemini-3-flash-preview", title: L("Gemini 3 Flash Preview")),
        Model(id: "gemini-2.5-flash-lite", title: L("Gemini 2.5 Flash-Lite")),
        Model(id: "gemini-2.5-flash", title: L("Gemini 2.5 Flash")),
        Model(id: "gemini-2.5-pro", title: L("Gemini 2.5 Pro")),
    ]

    static func model(withID id: String) -> Model? {
        models.first { $0.id == id }
    }

    static func transcriptionModels(in ids: [String]) -> [Model] {
        let available = Set(ids.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 })
        // An empty match stays empty. Falling back to the raw list would offer
        // models this engine cannot use. Unknown IDs need a catalog update.
        return models.filter { available.contains($0.id) }
    }

    static func fetchModels(
        apiKey: String, session: URLSession = ProviderNetworking.makeSession()
    ) async throws -> [Model] {
        var ids: [String] = []
        var pageToken: String?
        var seenTokens = Set<String>()
        repeat {
            try Task.checkCancellation()
            var request = try GeminiAPI.request(path: "models", apiKey: apiKey)
            var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
            if let pageToken { components.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            request.url = components.url
            request.timeoutInterval = 30
            let data = try await GeminiAPI.responseData(for: request, session: session)
            let page = try JSONDecoder().decode(ModelPage.self, from: data)
            ids.append(contentsOf: (page.models ?? []).map(\.name))
            pageToken = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
            if let pageToken, !seenTokens.insert(pageToken).inserted {
                throw TranscriptionError.invalidResponse
            }
        } while pageToken != nil
        return transcriptionModels(in: ids)
    }

    private struct ModelPage: Decodable {
        struct Entry: Decodable { let name: String }
        let models: [Entry]?
        let nextPageToken: String?
    }
}
