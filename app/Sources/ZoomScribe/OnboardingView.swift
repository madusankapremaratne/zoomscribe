import SwiftUI
import Transcription

/// First-launch walkthrough: what the app does, permissions, model download.
struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var transcription: TranscriptionService
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step = 0
    @State private var downloadProgress: Double?
    @State private var downloadError: String?

    private let steps = 4

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: permissions
                case 2: modelStep
                default: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(28)
            Divider()
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<steps, id: \.self) { i in
                        Circle().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                if step < steps - 1 {
                    Button("Continue") { step += 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Start Using ZoomScribe") { finish() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 600, height: 460)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "waveform.circle.fill").font(.system(size: 48)).foregroundStyle(Color.accentColor)
            Text("Welcome to ZoomScribe").font(.largeTitle.bold())
            bullet("record.circle", "Records your Zoom calls from the menu bar: the other participants and, if you like, your microphone.")
            bullet("text.bubble", "Transcribes them on this Mac with Whisper. Audio and text never leave your computer.")
            bullet("exclamationmark.bubble", "Highlights words it was unsure of, so you can check them against the audio.")
            bullet("person.2.wave.2", "Always tell everyone on a call before you record. Some people and places require consent.")
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Permissions").font(.title.bold())
            Text("Click Check to play a short sound. macOS will ask to allow ZoomScribe to record system audio.")
                .foregroundStyle(.secondary)
            PermissionsPanel()
        }
    }

    private var modelStep: some View {
        let model = WhisperModel.quick
        return VStack(alignment: .leading, spacing: 16) {
            Text("Speech model").font(.title.bold())
            Text("ZoomScribe needs a Whisper model to transcribe. The quick model is \(model.approximateSize) and is downloaded once. You can also let it download after your first recording.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if transcription.models.isDownloaded(model) {
                Label("\(model.title) is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let downloadProgress {
                ProgressView(value: downloadProgress) { Text("Downloading \(model.title)…") }
            } else {
                Button("Download Now") { download(model) }.buttonStyle(.borderedProminent)
            }
            if let downloadError { Text(downloadError).foregroundStyle(.red).font(.callout) }
            Text("The careful model (\(WhisperModel.careful.approximateSize)) is slower and better with accents. Get it in Settings, Transcription.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You're set").font(.largeTitle.bold())
            bullet("menubar.arrow.up.rectangle", "ZoomScribe lives in the menu bar (the waveform icon).")
            bullet("bell", "When a Zoom call starts you get a notification with a Record button.")
            bullet("keyboard", "Or press \(HotKey.displayString) anywhere to start and stop.")
            bullet("doc.text.magnifyingglass", "Transcripts open in the ZoomScribe window, where you can play, search and correct them.")
            Toggle("Open ZoomScribe at login", isOn: $model.openAtLoginRequested)
        }
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(Color.accentColor)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func download(_ model: WhisperModel) {
        downloadProgress = 0
        downloadError = nil
        Task {
            do {
                try await transcription.models.download(model) { fraction in
                    Task { @MainActor in downloadProgress = fraction }
                }
            } catch {
                downloadError = "Download failed: \(error.localizedDescription)"
            }
            downloadProgress = nil
        }
    }

    private func finish() {
        model.completeOnboarding()
        dismissWindow(id: "onboarding")
    }
}
