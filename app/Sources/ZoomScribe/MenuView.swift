import SwiftUI
import ZoomScribeCore

struct MenuView: View {
    @EnvironmentObject var model: AppModel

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

    private var sessionsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent").font(.caption.bold()).foregroundStyle(.secondary)
            if model.recentSessions.isEmpty {
                Text("No recordings yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.recentSessions) { session in
                Button {
                    model.reveal(session)
                } label: {
                    HStack {
                        Text(session.metadata.title).lineLimit(1)
                        Spacer()
                        Text(stateText(session)).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func stateText(_ session: Session) -> String {
        switch session.metadata.state {
        case .recording: return session.id == model.currentSession?.id ? "recording" : "interrupted"
        case .interrupted: return "recovered, " + formatDuration(session.metadata.durationSeconds)
        default: return formatDuration(session.metadata.durationSeconds)
        }
    }

    private var footer: some View {
        HStack {
            Button("Open Recordings Folder") { model.openSessionsFolder() }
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
