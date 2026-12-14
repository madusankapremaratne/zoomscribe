import Foundation
import WhisperKit
import ZoomScribeCore

/// Whisper models offered in the app. Core ML builds from argmaxinc/whisperkit-coreml.
public enum WhisperModel: String, CaseIterable, Identifiable, Sendable {
    /// Quick pass, like zoomscribe.py's default `small.en`.
    case quick = "openai_whisper-small.en"
    /// Careful pass, like `--model large-v3`, using the faster turbo variant.
    case careful = "openai_whisper-large-v3-v20240930_turbo"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .quick: return "Quick (small, English)"
        case .careful: return "Careful (large-v3 turbo)"
        }
    }

    public var approximateSize: String {
        switch self {
        case .quick: return "about 500 MB"
        case .careful: return "about 1.6 GB"
        }
    }

    /// English-only models must not be given another language.
    public var isEnglishOnly: Bool { rawValue.hasSuffix(".en") }
}

/// Downloads models into Application Support and tells whether they are present.
public struct ModelStore: Sendable {
    public let base: URL

    public init(base: URL? = nil) {
        self.base = base ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ZoomScribe/Models", isDirectory: true)
    }

    /// Where WhisperKit's downloader puts a variant under `base`.
    public func folder(for model: WhisperModel) -> URL {
        base.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(model.rawValue)", isDirectory: true)
    }

    public func isDownloaded(_ model: WhisperModel) -> Bool {
        let folder = folder(for: model)
        return ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    @discardableResult
    public func download(_ model: WhisperModel, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try await WhisperKit.download(variant: model.rawValue, downloadBase: base) { p in
            progress(p.fractionCompleted)
        }
    }

    public func delete(_ model: WhisperModel) throws {
        let folder = folder(for: model)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
}

/// SpeechEngine backed by WhisperKit (Core ML, runs on the Neural Engine / GPU).
public actor WhisperEngine: SpeechEngine {
    public nonisolated let modelName: String
    private let pipe: WhisperKit

    /// Loads a downloaded model. The first load compiles it for this Mac, which can take a minute.
    public init(model: WhisperModel, store: ModelStore = ModelStore()) async throws {
        modelName = model.rawValue
        let folder = store.isDownloaded(model) ? store.folder(for: model) : try await store.download(model)
        // tokenizerFolder: otherwise WhisperKit downloads the tokenizer to ~/Documents/huggingface.
        let config = WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: store.base,
                                      verbose: false, logLevel: .error,
                                      prewarm: false, load: true, download: false)
        pipe = try await WhisperKit(config)
    }

    public func transcribe(file: URL, prompt: String?, language: String) async throws -> [TranscriptSegment] {
        var promptTokens: [Int]?
        if let prompt, let tokenizer = pipe.tokenizer {
            let limit = tokenizer.specialTokens.specialTokenBegin
            // Whisper keeps at most ~224 prompt tokens; keep the end (the vocabulary list).
            promptTokens = Array(tokenizer.encode(text: " " + prompt).filter { $0 < limit }.suffix(200))
        }
        let englishOnly = modelName.hasSuffix(".en")
        let options = DecodingOptions(
            verbose: false, task: .transcribe, language: englishOnly ? "en" : language,
            temperature: 0, usePrefillPrompt: true, detectLanguage: false, skipSpecialTokens: true,
            wordTimestamps: true, promptTokens: promptTokens, chunkingStrategy: .vad)
        let results = try await pipe.transcribe(audioPath: file.path, decodeOptions: options)
        return results.flatMap(\.segments).compactMap(Self.convert)
    }

    static func convert(_ s: TranscriptionSegment) -> TranscriptSegment? {
        let text = stripDialogueDash(stripSpecialTokens(s.text))
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var words = (s.words ?? []).compactMap { w -> Word? in
            let t = stripSpecialTokens(w.word)
            return t.isEmpty ? nil : Word(t, start: Double(w.start), end: Double(w.end), probability: Double(w.probability))
        }
        if !words.isEmpty {
            words[0].text = stripDialogueDash(words[0].text)
            if words[0].text.trimmingCharacters(in: .whitespaces).isEmpty { words.removeFirst() }
        }
        return TranscriptSegment(start: Double(s.start), end: Double(s.end), text: text, words: words,
                                 avgLogprob: Double(s.avgLogprob), noSpeechProb: Double(s.noSpeechProb))
    }

    /// Whisper marks a change of speaker inside a window with a leading "- ".
    /// Speakers come from the tracks here, so the dash is noise.
    static func stripDialogueDash(_ text: String) -> String {
        text.replacingOccurrences(of: "^(\\s*)[-\u{2013}]\\s+", with: "$1", options: .regularExpression)
    }

    /// Removes `<|...|>` tokens that sometimes survive in segment text.
    static func stripSpecialTokens(_ text: String) -> String {
        text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
    }
}
