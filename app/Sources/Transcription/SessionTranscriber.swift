import Foundation
import ZoomScribeCore

/// Speech-to-text for one audio file. Times in the result are relative to the file.
public protocol SpeechEngine: Sendable {
    var modelName: String { get }
    func transcribe(file: URL, prompt: String?, language: String) async throws -> [TranscriptSegment]
}

public struct TranscriptionOptions: Sendable {
    public var language: String
    public var topic: String
    public var vocabulary: [String]
    public var corrections: [Correction]
    /// Segment files whose peak is below this (0...1) are treated as silence and skipped.
    public var silencePeak: Double

    public init(language: String = "en", topic: String = "", vocabulary: [String] = [],
                corrections: [Correction] = [], silencePeak: Double = 0.003) {
        self.language = language
        self.topic = topic
        self.vocabulary = vocabulary
        self.corrections = corrections
        self.silencePeak = silencePeak
    }

    /// Reads vocabulary.txt and corrections.tsv from the ZoomScribe folder.
    public static func fromFiles(_ paths: ZoomScribePaths, language: String = "en", topic: String = "") -> Self {
        TranscriptionOptions(language: language, topic: topic,
                             vocabulary: Vocabulary.load(paths.vocabulary),
                             corrections: Corrections.load(paths.corrections))
    }
}

public struct TranscriptionProgress: Sendable {
    /// 0...1 by audio duration.
    public var fraction: Double
    public var detail: String
}

/// Transcribes every track of a session, merges them into one timeline and writes
/// transcript.json, transcript.md, transcript.srt and transcript.txt.
public struct SessionTranscriber: Sendable {
    public let engine: any SpeechEngine
    public let store: SessionStore

    public init(engine: any SpeechEngine, store: SessionStore) {
        self.engine = engine
        self.store = store
    }

    @discardableResult
    public func run(_ input: Session, options: TranscriptionOptions,
                    progress: @Sendable (TranscriptionProgress) -> Void = { _ in }) async throws -> Transcript {
        var session = input
        let previousState = session.metadata.state
        session.metadata.state = .transcribing
        session.metadata.error = nil
        try? store.save(session)
        do {
            let transcript = try await transcribe(session, options: options, progress: progress)
            try write(transcript, for: session, corrections: options.corrections)
            session.metadata.state = .transcribed
            session.metadata.model = engine.modelName
            try store.save(session)
            return transcript
        } catch is CancellationError {
            session.metadata.state = previousState == .transcribing ? .recorded : previousState
            try? store.save(session)
            throw CancellationError()
        } catch {
            session.metadata.state = .failed
            session.metadata.error = "Transcription failed: \(error.localizedDescription)"
            try? store.save(session)
            throw error
        }
    }

    func transcribe(_ session: Session, options: TranscriptionOptions,
                    progress: @Sendable (TranscriptionProgress) -> Void) async throws -> Transcript {
        let prompt = Vocabulary.prompt(topic: options.topic, terms: options.vocabulary)
        let files = session.metadata.tracks.map { track in
            (track, session.segmentFiles(track).map { ($0, WavFile.duration(of: $0) ?? 0) })
        }
        let total = max(files.flatMap { $0.1 }.reduce(0) { $0 + $1.1 }, 0.001)
        var done = 0.0
        var byTrack: [Track.Role: [TranscriptSegment]] = [:]

        for (track, segments) in files {
            var offset = 0.0
            var results: [TranscriptSegment] = []
            for (file, duration) in segments {
                try Task.checkCancellation()
                progress(TranscriptionProgress(fraction: done / total,
                                               detail: "\(track.speakerLabel), \(file.lastPathComponent)"))
                if (try? WavFile.peak(of: file)) ?? 1 >= options.silencePeak {
                    let found = try await engine.transcribe(file: file, prompt: prompt, language: options.language)
                    results += found.map { shifted($0, by: offset) }
                }
                offset += duration
                done += duration
            }
            byTrack[track.role] = results.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        progress(TranscriptionProgress(fraction: 1, detail: "Writing transcript"))

        let segments: [TranscriptSegment]
        if session.metadata.tracks.count > 1 {
            segments = TrackMerger.merge(others: byTrack[.others] ?? [], me: byTrack[.me] ?? [])
        } else {
            segments = byTrack.values.first ?? []
        }
        return Transcript(segments: segments, model: engine.modelName, language: options.language)
    }

    func shifted(_ segment: TranscriptSegment, by offset: Double) -> TranscriptSegment {
        var s = segment
        s.start += offset
        s.end += offset
        s.words = s.words.map { var w = $0; w.start += offset; w.end += offset; return w }
        return s
    }

    /// Renders all output files from a transcript; also used after edits in the viewer.
    public func write(_ transcript: Transcript, for session: Session, corrections: [Correction]) throws {
        try TranscriptWriter.write(transcript, for: session, corrections: corrections)
    }
}

public enum TranscriptWriter {
    public static func write(_ transcript: Transcript, for session: Session, corrections: [Correction]) throws {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let meta = "Model: \(transcript.model). Transcribed \(formatter.string(from: transcript.createdAt))."
        try transcript.save(to: session.transcriptJSON)
        try Render.markdown(transcript.segments, corrections: corrections, title: session.metadata.title, meta: meta)
            .write(to: session.transcriptMarkdown, atomically: true, encoding: .utf8)
        try Render.srt(transcript.segments, corrections: corrections)
            .write(to: session.transcriptSRT, atomically: true, encoding: .utf8)
        try Render.plainText(transcript.segments, corrections: corrections)
            .write(to: session.transcriptText, atomically: true, encoding: .utf8)
    }
}
