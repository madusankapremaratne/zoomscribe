import Foundation

/// Turns transcript segments into Markdown, SRT and plain text. Port of zoomscribe.py's
/// rendering, with one fix: corrections are matched against the words themselves, so a
/// correction like "Coin E" -> "COINE" works even when the model was unsure of those words.
public enum Render {
    /// Words below this probability get a `[?]` mark.
    public static let lowWordProbability = 0.5
    /// Segments below this average log-probability go to "Needs review".
    public static let lowSegmentLogprob = -1.0

    public static func stamp(_ seconds: Double, srt: Bool = false) -> String {
        let millis = Int((seconds * 1000).rounded())
        let h = millis / 3_600_000, m = millis / 60_000 % 60, s = millis / 1000 % 60, ms = millis % 1000
        return srt ? String(format: "%02d:%02d:%02d,%03d", h, m, s, ms) : String(format: "%02d:%02d:%02d", h, m, s)
    }

    public struct Line: Equatable, Sendable {
        /// Text with corrections applied and `[?]` after unsure words.
        public var marked: String
        /// Same text without marks.
        public var plain: String
        /// Whether any word not covered by a correction is unsure.
        public var hasUnsureWords: Bool
    }

    /// Text of a segment for display. Edited text wins and counts as reviewed.
    public static func line(_ segment: TranscriptSegment, corrections: [Correction] = [],
                            threshold: Double = lowWordProbability) -> Line {
        if let edited = segment.editedText {
            let text = edited.trimmingCharacters(in: .whitespacesAndNewlines)
            return Line(marked: text, plain: text, hasUnsureWords: false)
        }
        guard !segment.words.isEmpty else {
            let text = Corrections.apply(segment.text, corrections).trimmingCharacters(in: .whitespacesAndNewlines)
            return Line(marked: text, plain: text, hasUnsureWords: false)
        }

        // Concatenate words, remember where each one ends (UTF-16 offsets).
        let plainSource = segment.words.map(\.text).joined()
        var wordRanges: [(range: Range<Int>, unsure: Bool)] = []
        var offset = 0
        for word in segment.words {
            let length = word.text.utf16.count
            let unsure = word.probability < threshold && !word.text.trimmingCharacters(in: .whitespaces).isEmpty
            wordRanges.append((offset..<(offset + length), unsure))
            offset += length
        }
        let matches = Corrections.matches(in: plainSource, corrections)
        // A word a correction touches is considered fixed: no mark.
        var markAt = Set<Int>()
        var unsureLeft = false
        for w in wordRanges where w.unsure {
            let overlap = matches.contains { m in
                m.range.overlaps(w.range.lowerBound..<max(w.range.upperBound, w.range.lowerBound + 1))
            }
            if !overlap {
                markAt.insert(w.range.upperBound)
                unsureLeft = true
            }
        }

        let source = Array(plainSource.utf16)
        var marked: [UInt16] = []
        var plain: [UInt16] = []
        let mark = Array("[?]".utf16)
        var i = 0
        var next = matches.makeIterator()
        var pending = next.next()
        while i < source.count {
            if let m = pending, m.range.lowerBound == i {
                let replacement = Array(m.replacement.utf16)
                marked += replacement
                plain += replacement
                i = m.range.upperBound
                pending = next.next()
            } else {
                marked.append(source[i])
                plain.append(source[i])
                i += 1
            }
            if markAt.contains(i) { marked += mark }
        }
        func string(_ units: [UInt16]) -> String {
            String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Line(marked: string(marked), plain: string(plain), hasUnsureWords: unsureLeft)
    }

    public static func needsReview(_ segment: TranscriptSegment, corrections: [Correction] = [],
                                   threshold: Double = lowWordProbability) -> Bool {
        guard segment.editedText == nil else { return false }
        return line(segment, corrections: corrections, threshold: threshold).hasUnsureWords
            || segment.avgLogprob < lowSegmentLogprob
    }

    static func prefix(_ segment: TranscriptSegment) -> String {
        segment.speakerLabel.map { "\($0): " } ?? ""
    }

    public static func markdown(_ segments: [TranscriptSegment], corrections: [Correction] = [],
                                title: String = "Call transcript", meta: String = "") -> String {
        var lines = ["# \(title)", ""]
        if !meta.isEmpty { lines += [meta, ""] }
        lines += ["`[?]` after a word means the model was unsure of it. Check those against the audio.",
                  "", "## Transcript", ""]
        for segment in segments {
            let text = line(segment, corrections: corrections).marked
            if let speaker = segment.speakerLabel {
                lines.append("**[\(stamp(segment.start))] \(speaker):** \(text)")
            } else {
                lines.append("**[\(stamp(segment.start))]** \(text)")
            }
            lines.append("")
        }
        lines += ["## Needs review", ""]
        let review = segments.filter { needsReview($0, corrections: corrections) }
        if review.isEmpty {
            lines.append("Nothing flagged.")
        } else {
            for segment in review {
                lines.append("- [\(stamp(segment.start))] \(prefix(segment))\(line(segment, corrections: corrections).marked)")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    public static func srt(_ segments: [TranscriptSegment], corrections: [Correction] = []) -> String {
        var out: [String] = []
        for (n, segment) in segments.enumerated() {
            out += ["\(n + 1)", "\(stamp(segment.start, srt: true)) --> \(stamp(segment.end, srt: true))",
                    prefix(segment) + line(segment, corrections: corrections).plain, ""]
        }
        return out.joined(separator: "\n")
    }

    /// Plain text, one line per segment, consecutive segments of one speaker joined.
    public static func plainText(_ segments: [TranscriptSegment], corrections: [Correction] = []) -> String {
        var paragraphs: [(speaker: String?, start: Double, text: String)] = []
        for segment in segments {
            let text = line(segment, corrections: corrections).plain
            guard !text.isEmpty else { continue }
            if let last = paragraphs.last, last.speaker == segment.speakerLabel, segment.speakerLabel != nil {
                paragraphs[paragraphs.count - 1].text += " " + text
            } else {
                paragraphs.append((segment.speakerLabel, segment.start, text))
            }
        }
        return paragraphs.map { p in
            "[\(stamp(p.start))] " + (p.speaker.map { "\($0): " } ?? "") + p.text
        }.joined(separator: "\n\n") + "\n"
    }
}

// MARK: - Merging the two tracks

public enum TrackMerger {
    /// Merges "Others" and "Me" segments into one timeline.
    ///
    /// Without headphones the microphone also picks up the other side from the speakers.
    /// A "Me" segment that overlaps an "Others" segment in time and says mostly the same
    /// words is that echo, and is dropped.
    public static func merge(others: [TranscriptSegment], me: [TranscriptSegment]) -> [TranscriptSegment] {
        let labelledOthers = others.map { var s = $0; s.speaker = .others; return s }
        let labelledMe = me.map { var s = $0; s.speaker = .me; return s }
            .filter { mine in !labelledOthers.contains { isEcho(mine, of: $0) } }
        return (labelledOthers + labelledMe).sorted {
            $0.start == $1.start ? ($0.speaker == .others && $1.speaker == .me) : $0.start < $1.start
        }
    }

    static func isEcho(_ mine: TranscriptSegment, of theirs: TranscriptSegment) -> Bool {
        let overlap = min(mine.end, theirs.end) - max(mine.start, theirs.start)
        let duration = max(mine.end - mine.start, 0.001)
        guard overlap / duration >= 0.5 else { return false }
        let a = wordSet(mine.text), b = wordSet(theirs.text)
        guard !a.isEmpty else { return true }
        return Double(a.intersection(b).count) / Double(a.count) >= 0.6
    }

    static func wordSet(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }
}
