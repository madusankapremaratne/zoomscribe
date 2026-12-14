import Foundation
import SwiftUI
import Transcription
import ZoomScribeCore

/// The transcript of the session shown in the main window, with editing and review.
@MainActor
final class TranscriptDocument: ObservableObject {
    @Published private(set) var session: Session
    @Published private(set) var transcript: Transcript?
    @Published private(set) var corrections: [Correction] = []
    @Published var editingID: UUID?
    @Published var loadError: String?

    let store: SessionStore

    init(session: Session, store: SessionStore) {
        self.session = session
        self.store = store
        reload()
    }

    func reload() {
        session = store.load(folder: session.folder) ?? session
        corrections = Corrections.load(store.paths.corrections)
        do {
            transcript = FileManager.default.fileExists(atPath: session.transcriptJSON.path)
                ? try Transcript.load(from: session.transcriptJSON) : nil
            loadError = nil
        } catch {
            transcript = nil
            loadError = "Could not read transcript.json: \(error.localizedDescription)"
        }
    }

    var flaggedIDs: [UUID] { transcript?.flaggedSegmentIDs(corrections: corrections) ?? [] }

    func line(_ segment: TranscriptSegment) -> Render.Line {
        Render.line(segment, corrections: corrections)
    }

    func isFlagged(_ segment: TranscriptSegment) -> Bool {
        Render.needsReview(segment, corrections: corrections)
    }

    func saveEdit(_ text: String, for id: UUID) {
        guard var transcript else { return }
        transcript.setEdit(text, for: id, corrections: corrections)
        persist(transcript)
        editingID = nil
    }

    func revertEdit(_ id: UUID) {
        guard var transcript else { return }
        transcript.setEdit(nil, for: id)
        persist(transcript)
    }

    /// Adds a rule to corrections.tsv; it applies to this and every future transcript.
    func addCorrection(_ correction: Correction) {
        do {
            try Corrections.add(correction, to: store.paths.corrections)
            corrections = Corrections.load(store.paths.corrections)
            if let transcript { persist(transcript) }
        } catch {
            loadError = "Could not save the correction: \(error.localizedDescription)"
        }
    }

    private func persist(_ transcript: Transcript) {
        self.transcript = transcript
        do {
            try TranscriptWriter.write(transcript, for: session, corrections: corrections)
        } catch {
            loadError = "Could not save: \(error.localizedDescription)"
        }
    }

    /// The next (or previous) flagged segment after `current`, wrapping around.
    func flagged(after current: UUID?, forward: Bool = true) -> UUID? {
        let flagged = flaggedIDs
        guard !flagged.isEmpty, let segments = transcript?.segments else { return nil }
        guard let current, let index = segments.firstIndex(where: { $0.id == current }) else {
            return forward ? flagged.first : flagged.last
        }
        let ordered = forward ? Array(segments[(index + 1)...] + segments[..<index])
                              : Array((segments[..<index].reversed()) + segments[(index + 1)...].reversed())
        return ordered.first { flagged.contains($0.id) }?.id
    }
}
