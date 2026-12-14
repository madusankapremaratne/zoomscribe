import Foundation

/// A recognized word with its timing and the model's confidence.
public struct Word: Codable, Hashable, Sendable {
    /// Text as produced by the model, usually with a leading space (" Hello").
    public var text: String
    public var start: Double
    public var end: Double
    public var probability: Double

    public init(_ text: String, start: Double = 0, end: Double = 0, probability: Double = 1) {
        self.text = text
        self.start = start
        self.end = end
        self.probability = probability
    }
}

/// One stretch of speech. Mirrors `Segment` in zoomscribe.py, plus speaker and user edits.
public struct TranscriptSegment: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var text: String
    public var words: [Word]
    public var avgLogprob: Double
    public var noSpeechProb: Double
    public var speaker: Track.Role?
    /// Text typed by the user in the review screen; replaces the model's text everywhere.
    public var editedText: String?

    public init(id: UUID = UUID(), start: Double, end: Double, text: String, words: [Word] = [],
                avgLogprob: Double = 0, noSpeechProb: Double = 0, speaker: Track.Role? = nil,
                editedText: String? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.words = words
        self.avgLogprob = avgLogprob
        self.noSpeechProb = noSpeechProb
        self.speaker = speaker
        self.editedText = editedText
    }

    public var speakerLabel: String? { speaker.map { $0 == .me ? "Me" : "Others" } }
}

/// Contents of `transcript.json`: the source of truth that .md, .srt and .txt are rendered from.
public struct Transcript: Codable, Hashable, Sendable {
    public var segments: [TranscriptSegment]
    public var model: String
    public var language: String
    public var createdAt: Date

    public init(segments: [TranscriptSegment], model: String, language: String = "en", createdAt: Date = Date()) {
        self.segments = segments
        self.model = model
        self.language = language
        self.createdAt = createdAt
    }

    public static func load(from url: URL) throws -> Transcript {
        try SessionStore.decoder.decode(Transcript.self, from: Data(contentsOf: url))
    }

    public func save(to url: URL) throws {
        try SessionStore.encoder.encode(self).write(to: url, options: .atomic)
    }
}

// MARK: - Vocabulary and corrections

public enum Vocabulary {
    /// One term per line; blank lines and `#` comments are skipped.
    public static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    public static func load(_ url: URL) -> [String] {
        (try? String(contentsOf: url, encoding: .utf8)).map(parse) ?? []
    }

    /// The prompt given to Whisper: an optional topic plus the vocabulary.
    public static func prompt(topic: String, terms: [String]) -> String? {
        var parts: [String] = []
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty { parts.append(topic.hasSuffix(".") ? topic : topic + ".") }
        if !terms.isEmpty { parts.append("Names and terms: " + terms.joined(separator: ", ") + ".") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    public static let defaultFile = """
        # One term per line. Names and jargon Whisper tends to mishear.
        # They are given to Whisper as a prompt before transcribing.
        Zoom
        Whisper

        """
}

public struct Correction: Hashable, Codable, Sendable {
    public var wrong: String
    public var right: String

    public init(_ wrong: String, _ right: String) {
        self.wrong = wrong
        self.right = right
    }
}

public enum Corrections {
    /// Tab separated `wrong<TAB>right` lines; `#` starts a comment; lines without a tab are ignored.
    public static func parse(_ text: String) -> [Correction] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let tab = line.firstIndex(of: "\t") else { return nil }
            let wrong = line[..<tab].trimmingCharacters(in: .whitespaces)
            let right = line[line.index(after: tab)...].trimmingCharacters(in: .whitespaces)
            return wrong.isEmpty ? nil : Correction(wrong, right)
        }
    }

    public static func load(_ url: URL) -> [Correction] {
        (try? String(contentsOf: url, encoding: .utf8)).map(parse) ?? []
    }

    public static func serialize(_ corrections: [Correction]) -> String {
        "# wrong<TAB>right, applied after transcription (whole words, any case)\n"
            + corrections.map { "\($0.wrong)\t\($0.right)\n" }.joined()
    }

    public static let defaultFile = "# wrong<TAB>right, applied after transcription (whole words, any case)\n"

    static func regex(for wrong: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "(?<!\\w)" + NSRegularExpression.escapedPattern(for: wrong) + "(?!\\w)",
                                 options: [.caseInsensitive])
    }

    /// Whole-word, case-insensitive replacement, applied in order (same as zoomscribe.py).
    public static func apply(_ text: String, _ corrections: [Correction]) -> String {
        var text = text
        for c in corrections {
            guard let regex = regex(for: c.wrong) else { continue }
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                  withTemplate: NSRegularExpression.escapedTemplate(for: c.right))
        }
        return text
    }

    /// Non-overlapping match ranges (UTF-16 offsets) of all corrections in `text`;
    /// earlier corrections win where two overlap.
    static func matches(in text: String, _ corrections: [Correction]) -> [(range: Range<Int>, replacement: String)] {
        var found: [(range: Range<Int>, replacement: String)] = []
        let whole = NSRange(text.startIndex..., in: text)
        for c in corrections {
            guard let regex = regex(for: c.wrong) else { continue }
            for m in regex.matches(in: text, range: whole) {
                let r = m.range.location..<(m.range.location + m.range.length)
                if !r.isEmpty, !found.contains(where: { $0.range.overlaps(r) }) {
                    found.append((r, c.right))
                }
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}

// MARK: - Editing and search

extension Transcript {
    /// Sets or clears (nil, or same as the model's text) the user's edit of one segment.
    public mutating func setEdit(_ text: String?, for segmentID: UUID, corrections: [Correction] = []) {
        guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return }
        var original = segments[index]
        original.editedText = nil
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == nil || trimmed!.isEmpty || trimmed == Render.line(original, corrections: corrections).plain {
            segments[index].editedText = nil
        } else {
            segments[index].editedText = trimmed
        }
    }

    public func flaggedSegmentIDs(corrections: [Correction] = []) -> [UUID] {
        segments.filter { Render.needsReview($0, corrections: corrections) }.map(\.id)
    }

    /// The segment playing at `time`, if any.
    public func segment(at time: Double) -> TranscriptSegment? {
        segments.last { $0.start <= time + 0.05 && time < max($0.end, $0.start + 0.5) }
    }
}

extension Corrections {
    /// Adds or replaces a rule in a corrections file, keeping its other lines and comments.
    public static func add(_ correction: Correction, to url: URL) throws {
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? defaultFile
        var lines = existing.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        lines.removeAll { line in
            parse(line).first.map { $0.wrong.caseInsensitiveCompare(correction.wrong) == .orderedSame } ?? false
        }
        lines.append("\(correction.wrong)\t\(correction.right)")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

public enum TranscriptSearch {
    /// Case- and diacritic-insensitive match of every word of `query` in `text`.
    public static func matches(_ query: String, in text: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// A short excerpt around the first match, for search results.
    public static func snippet(_ query: String, in text: String, radius: Int = 40) -> String? {
        guard let first = query.split(whereSeparator: \.isWhitespace).first,
              let range = text.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        let body = text[start..<end].replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return (start > text.startIndex ? "…" : "") + body + (end < text.endIndex ? "…" : "")
    }
}
