import AppKit
import SwiftUI
import Transcription
import ZoomScribeCore

/// Main window: all recordings on the left, the selected transcript on the right.
struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var transcription: TranscriptionService
    @State private var query = ""

    private var results: [Session] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return model.allSessions }
        return model.allSessions.filter {
            TranscriptSearch.matches(trimmed, in: $0.metadata.title + " " + model.searchText(for: $0))
        }
    }

    var body: some View {
        NavigationSplitView {
            List(results, selection: $model.selectedSessionID) { session in
                SessionRow(session: session, query: query)
                    .tag(session.id)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .searchable(text: $query, placement: .sidebar, prompt: "Search transcripts")
            .overlay {
                if results.isEmpty {
                    Text(query.isEmpty ? "No recordings yet" : "No matches")
                        .foregroundStyle(.secondary)
                }
            }
        } detail: {
            if let id = model.selectedSessionID, let session = model.allSessions.first(where: { $0.id == id }) {
                TranscriptScreen(session: session, store: model.store)
                    .id(session.id)
            } else {
                Text("Select a recording").foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .onAppear {
            model.reloadSessions()
            NSApp.setActivationPolicy(.regular)
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}

struct SessionRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var transcription: TranscriptionService
    let session: Session
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.metadata.title).lineLimit(1)
            HStack(spacing: 6) {
                Text(formatDuration(session.metadata.durationSeconds))
                Text("·")
                Text(status)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !query.isEmpty, let snippet = TranscriptSearch.snippet(query, in: model.searchText(for: session)) {
                Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private var status: String {
        if transcription.current?.sessionID == session.id { return "transcribing" }
        if transcription.isQueued(session.id) { return "waiting" }
        switch session.metadata.state {
        case .recording: return session.id == model.currentSession?.id ? "recording" : "interrupted"
        case .recorded: return "not transcribed"
        case .interrupted: return "recovered"
        case .transcribing: return "not transcribed"
        case .transcribed: return "transcript"
        case .failed: return "failed"
        }
    }
}

// MARK: - Transcript

struct TranscriptScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var transcription: TranscriptionService
    @StateObject private var document: TranscriptDocument
    @StateObject private var player = SessionPlayer()
    @State private var selection: UUID?
    @State private var onlyFlagged = false
    @State private var followPlayback = true
    @State private var draft = ""
    @State private var correctionDraft: CorrectionDraft?

    init(session: Session, store: SessionStore) {
        _document = StateObject(wrappedValue: TranscriptDocument(session: session, store: store))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            playerBar
            Divider()
            content
        }
        .task { await player.load(document.session) }
        .onChange(of: model.transcriptsVersion) { document.reload() }
        .onChange(of: player.currentTime) { _, time in
            guard followPlayback, player.isPlaying, document.editingID == nil,
                  let playing = document.transcript?.segment(at: time) else { return }
            if selection != playing.id { selection = playing.id }
        }
        .sheet(item: $correctionDraft) { draft in
            CorrectionSheet(draft: draft) { correction in
                document.addCorrection(correction)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(document.session.metadata.title).font(.title2.bold())
                HStack(spacing: 8) {
                    Text(document.session.metadata.createdAt.formatted(date: .abbreviated, time: .shortened))
                    Text(formatDuration(document.session.metadata.durationSeconds))
                    if let model = document.transcript?.model { Text(modelName(model)) }
                    if document.session.metadata.tracks.count > 1 { Text("Me + Others") }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Transcribe Again (Quick)") { model.transcribe(document.session, model: .quick) }
                Button("Transcribe Carefully (large model)") { model.transcribe(document.session, model: .careful) }
            } label: {
                Label("Transcribe", systemImage: "text.badge.checkmark")
            }
            .disabled(transcription.isQueued(document.session.id))
            .fixedSize()
            Menu {
                Button("Copy Transcript") { model.copyTranscript(document.session) }
                    .disabled(document.transcript == nil)
                Button("Open Markdown") { NSWorkspace.shared.open(document.session.transcriptMarkdown) }
                    .disabled(document.transcript == nil)
                Button("Open Subtitles (.srt)") { NSWorkspace.shared.open(document.session.transcriptSRT) }
                    .disabled(document.transcript == nil)
                Divider()
                Button("Show in Finder") { model.reveal(document.session) }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .fixedSize()
        }
        .padding()
    }

    private func modelName(_ raw: String) -> String {
        WhisperModel(rawValue: raw)?.title ?? raw.replacingOccurrences(of: "openai_whisper-", with: "")
    }

    // MARK: Player

    private var playerBar: some View {
        HStack(spacing: 10) {
            Button { player.skip(-5) } label: { Image(systemName: "gobackward.5") }
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(document.editingID != nil)
            Button { player.skip(5) } label: { Image(systemName: "goforward.5") }
            Text(Render.stamp(player.currentTime)).monospacedDigit().font(.callout)
            Slider(value: Binding(get: { player.currentTime }, set: { player.seek(to: $0) }),
                   in: 0...max(player.duration, 0.1))
            Text(Render.stamp(player.duration)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
            Toggle("Follow", isOn: $followPlayback).toggleStyle(.checkbox).font(.callout)
        }
        .buttonStyle(.borderless)
        .disabled(!player.isReady)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let transcript = document.transcript {
            VStack(spacing: 0) {
                reviewBar
                Divider()
                ScrollViewReader { proxy in
                    List(selection: $selection) {
                        ForEach(transcript.segments.filter { !onlyFlagged || document.isFlagged($0) }) { segment in
                            segmentRow(segment).tag(segment.id).id(segment.id)
                        }
                    }
                    .listStyle(.inset)
                    .onChange(of: selection) { _, id in
                        if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                if let error = document.loadError { Text(error).foregroundStyle(.red) }
                if transcription.isQueued(document.session.id) {
                    ProgressView("Transcribing…")
                } else {
                    Text(document.session.metadata.error ?? "This recording has no transcript yet.")
                        .foregroundStyle(.secondary)
                    Button("Transcribe") { model.transcribe(document.session) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var reviewBar: some View {
        let count = document.flaggedIDs.count
        return HStack {
            Image(systemName: count == 0 ? "checkmark.circle" : "exclamationmark.bubble")
                .foregroundStyle(count == 0 ? .green : .orange)
            Text(count == 0 ? "Nothing needs review" : "\(count) line\(count == 1 ? "" : "s") to review")
            Spacer()
            Toggle("Only these", isOn: $onlyFlagged).toggleStyle(.checkbox).disabled(count == 0)
            Button {
                jump(forward: false)
            } label: { Label("Previous", systemImage: "chevron.up") }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(count == 0)
            Button {
                jump(forward: true)
            } label: { Label("Next", systemImage: "chevron.down") }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(count == 0)
        }
        .font(.callout)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    /// Selects the next flagged line and plays it, for listening while correcting.
    private func jump(forward: Bool) {
        guard let id = document.flagged(after: selection, forward: forward),
              let segment = document.transcript?.segments.first(where: { $0.id == id }) else { return }
        selection = id
        player.play(from: max(0, segment.start - 0.5))
    }

    @ViewBuilder
    private func segmentRow(_ segment: TranscriptSegment) -> some View {
        let isEditing = document.editingID == segment.id
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                player.play(from: segment.start)
            } label: {
                Text(Render.stamp(segment.start)).monospacedDigit()
            }
            .buttonStyle(.link)
            .font(.callout)
            .help("Play from here")

            if let speaker = segment.speakerLabel {
                Text(speaker)
                    .font(.callout.bold())
                    .foregroundStyle(segment.speaker == .me ? Color.accentColor : Color.purple)
                    .frame(width: 52, alignment: .leading)
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Text", text: $draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { document.saveEdit(draft, for: segment.id) }
                    HStack {
                        Button("Save") { document.saveEdit(draft, for: segment.id) }
                            .keyboardShortcut(.return, modifiers: [.command])
                        Button("Cancel") { document.editingID = nil }
                            .keyboardShortcut(.cancelAction)
                        Button("Play") { player.play(from: segment.start) }
                    }
                    .controlSize(.small)
                }
            } else {
                Text(highlighted(document.line(segment).marked))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if segment.editedText != nil {
                    Image(systemName: "pencil.circle").foregroundStyle(.secondary).help("Edited")
                } else if document.isFlagged(segment) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).help("Needs review")
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { startEditing(segment) }
        .contextMenu {
            Button("Play from Here") { player.play(from: segment.start) }
            Button("Edit Text") { startEditing(segment) }
            Button("Add Correction…") { correctionDraft = CorrectionDraft(segment: segment, line: document.line(segment)) }
            if segment.editedText != nil {
                Button("Revert to Model's Text") { document.revertEdit(segment.id) }
            }
            Divider()
            Button("Copy Line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(document.line(segment).plain, forType: .string)
            }
        }
    }

    private func startEditing(_ segment: TranscriptSegment) {
        draft = document.line(segment).plain
        document.editingID = segment.id
        selection = segment.id
        player.pause()
    }

    /// Shows words the model was unsure of (marked "word[?]") highlighted, without the mark.
    private func highlighted(_ marked: String) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(marked)
        while let mark = rest.range(of: "[?]") {
            let before = rest[..<mark.lowerBound]
            let wordStart = before.lastIndex(where: { $0.isWhitespace }).map(before.index(after:)) ?? before.startIndex
            result += AttributedString(String(before[..<wordStart]))
            var word = AttributedString(String(before[wordStart...]))
            word.backgroundColor = .orange.opacity(0.25)
            word.underlineStyle = .single
            result += word
            rest = rest[mark.upperBound...]
        }
        result += AttributedString(String(rest))
        return result
    }
}

// MARK: - Corrections

struct CorrectionDraft: Identifiable {
    let id = UUID()
    var wrong: String
    var right: String

    /// Prefills with the words the model was unsure of, or the whole line.
    init(segment: TranscriptSegment, line: Render.Line) {
        let unsure = segment.words.filter { $0.probability < Render.lowWordProbability }
            .map { $0.text.trimmingCharacters(in: .whitespaces) }
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        wrong = unsure.isEmpty ? line.plain : unsure.joined(separator: " ")
        right = wrong
    }
}

struct CorrectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: CorrectionDraft
    let onSave: (Correction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Correction").font(.headline)
            Text("Whenever a transcript contains the first text as whole words, in any case, it is replaced by the second. Saved in corrections.tsv and used for every transcript.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Heard as", text: $draft.wrong)
                TextField("Should be", text: $draft.right)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    onSave(Correction(draft.wrong.trimmingCharacters(in: .whitespaces),
                                      draft.right.trimmingCharacters(in: .whitespaces)))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.wrong.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
