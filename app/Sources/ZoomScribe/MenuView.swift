import SwiftUI
import Transcription
import ZoomScribeCore

struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var transcription: TranscriptionService
    @Environment(\.openWindow) private var openWindow

    private func openLibrary(select session: Session? = nil) {
        if let session { model.selectedSessionID = session.id }
        openWindow(id: "library")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            if model.isRecording {
                recordingPanel
            } else if model.showConsentPrompt {
                consentPrompt
            } else {
                idlePanel
            }
            if let message = model.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if transcription.current != nil {
                Divider()
                transcriptionPanel
            }
            if let error = transcription.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            sessionsList
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    private var header: some View {
        HStack {
            Image(systemName: "waveform")
            Text("ZoomScribe").font(.headline)
            Spacer()
            if model.isRecording {
                Label("Recording", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption.bold())
            } else if model.meetingInProgress {
                Label("Zoom call detected", systemImage: "video.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var idlePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.requestStart()
            } label: {
                Label("Start Recording", systemImage: "record.circle")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(model.phase != .idle)
            .keyboardShortcut("r", modifiers: [.command])

            Toggle("Record my microphone too", isOn: $model.recordMicrophone)
                .font(.callout)
            Text("Records Zoom's audio directly, no extra audio setup. Shortcut \(HotKey.displayString).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var consentPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Tell everyone you are recording", systemImage: "person.2.wave.2")
                .font(.callout.bold())
            Text("Some people and places require consent before a call is recorded. You can paste this into the Zoom chat:")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Text(AppModel.consentMessage)
                .font(.caption)
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Copy Message") { model.copyConsentMessage() }
                Spacer()
                Button("Cancel") { model.showConsentPrompt = false }
                Button("Start Recording") { model.start() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            Toggle("Don't show this again", isOn: $model.skipConsentPrompt)
                .font(.caption)
        }
    }

    private var recordingPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(formatDuration(model.status.elapsed))
                    .font(.system(size: 28, weight: .medium, design: .rounded).monospacedDigit())
                Spacer()
                Text(model.status.appIsPlaying ? "Zoom audio on" : "Waiting for Zoom audio")
                    .font(.caption)
                    .foregroundStyle(model.status.appIsPlaying ? .green : .secondary)
            }
            LevelMeter(label: "Others", level: model.status.othersLevel, active: model.status.tapActive)
            if model.currentSession?.metadata.tracks.contains(.me) == true {
                LevelMeter(label: "Me", level: model.status.meLevel, active: model.status.micActive)
            }
            HStack {
                Button("Copy Consent Message") { model.copyConsentMessage() }
                Spacer()
                Button(role: .destructive) {
                    model.stop()
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut("r", modifiers: [.command])
            }
        }
    }

    private var transcriptionPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Transcribing \(transcription.current?.title ?? "")")
                    .font(.callout).lineLimit(1)
                Spacer()
                Button("Cancel") { transcription.cancelCurrent() }
                    .buttonStyle(.borderless).font(.caption)
            }
            switch transcription.activity {
            case .downloading(let fraction):
                ProgressView(value: fraction) {
                    Text("Downloading \(transcription.current?.model.title ?? "model"), \(transcription.current?.model.approximateSize ?? "") (first time only)")
                        .font(.caption)
                }
            case .loadingModel:
                ProgressView { Text("Preparing the model. The first time takes a minute or two.").font(.caption) }
            case .transcribing(let fraction, let detail):
                ProgressView(value: fraction) { Text(detail).font(.caption).foregroundStyle(.secondary) }
            case nil:
                ProgressView()
            }
            if transcription.queue.count > 0 {
                Text("\(transcription.queue.count) more waiting").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var sessionsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent").font(.caption.bold()).foregroundStyle(.secondary)
            if model.recentSessions.isEmpty {
                Text("No recordings yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.recentSessions) { session in
                HStack {
                    Button {
                        openLibrary(select: session)
                    } label: {
                        HStack {
                            Image(systemName: model.hasTranscript(session) ? "doc.text" : "waveform")
                                .foregroundStyle(.secondary)
                            Text(session.metadata.title).lineLimit(1)
                            Spacer()
                            Text(stateText(session)).foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    sessionMenu(session)
                }
            }
        }
    }

    private func sessionMenu(_ session: Session) -> some View {
        Menu {
            let busy = transcription.isQueued(session.id) || session.id == model.currentSession?.id
            Button("Transcribe") { model.transcribe(session, model: .quick) }.disabled(busy)
            Button("Transcribe Carefully (large model)") { model.transcribe(session, model: .careful) }.disabled(busy)
            Divider()
            Button("Open in ZoomScribe") { openLibrary(select: session) }
            Button("Copy Transcript") { model.copyTranscript(session) }.disabled(!model.hasTranscript(session))
            Button("Show in Finder") { model.reveal(session) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func stateText(_ session: Session) -> String {
        if transcription.current?.sessionID == session.id {
            if case .transcribing(let fraction, _) = transcription.activity {
                return "transcribing \(Int(fraction * 100))%"
            }
            return "preparing"
        }
        if transcription.isQueued(session.id) { return "waiting" }
        switch session.metadata.state {
        case .recording: return session.id == model.currentSession?.id ? "recording" : "interrupted"
        case .interrupted: return "recovered, " + formatDuration(session.metadata.durationSeconds)
        case .failed: return "failed"
        default: return formatDuration(session.metadata.durationSeconds)
        }
    }

    private var footer: some View {
        HStack {
            Button("Open ZoomScribe") { openLibrary() }
            SettingsLink { Text("Settings…") }
                .simultaneousGesture(TapGesture().onEnded { NSApp.activate(ignoringOtherApps: true) })
            if model.updater.isConfigured {
                Button("Updates") { model.updater.checkForUpdates() }
            }
            Spacer()
            Button("Quit") {
                if model.isRecording { model.stop() }
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .font(.callout)
    }
}

struct LevelMeter: View {
    let label: String
    let level: Float
    let active: Bool

    /// 0...1 over -60...0 dBFS.
    private var fraction: Double {
        guard level.isFinite else { return 0 }
        return Double(max(0, min(1, (level + 60) / 60)))
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).frame(width: 44, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(fraction > 0.9 ? Color.orange : Color.green)
                        .frame(width: geo.size.width * fraction)
                        .animation(.linear(duration: 0.2), value: fraction)
                }
            }
            .frame(height: 6)
            .opacity(active ? 1 : 0.4)
        }
    }
}
