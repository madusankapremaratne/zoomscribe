import AppKit
import ServiceManagement
import SwiftUI
import Transcription
import ZoomScribeCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            TranscriptionSettings().tabItem { Label("Transcription", systemImage: "text.bubble") }
            VocabularySettings().tabItem { Label("Vocabulary", systemImage: "character.book.closed") }
            CorrectionsSettings().tabItem { Label("Corrections", systemImage: "arrow.left.arrow.right") }
            PermissionsPanel().padding(20).tabItem { Label("Permissions", systemImage: "lock.shield") }
        }
        .frame(width: 620, height: 440)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Recording") {
                Toggle("Record my microphone", isOn: $model.recordMicrophone)
                Toggle("Remind me to tell everyone before recording", isOn: Binding(
                    get: { !model.skipConsentPrompt }, set: { model.skipConsentPrompt = !$0 }))
                Toggle("Notify me when a Zoom call starts", isOn: $model.notifyOnMeeting)
                Picker("Split audio files every", selection: $model.segmentSeconds) {
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                    Text("10 minutes").tag(600)
                }
            }
            Section("Storage") {
                LabeledContent("Recordings folder") {
                    HStack {
                        Text(model.store.paths.home.path).truncationMode(.middle).lineLimit(1)
                            .foregroundStyle(.secondary)
                        Button("Change…") { chooseFolder() }
                        Button("Show") { NSWorkspace.shared.open(model.store.paths.home) }
                    }
                }
                Picker("Keep recorded audio", selection: $model.keepAudioDays) {
                    Text("Forever").tag(0)
                    Text("90 days").tag(90)
                    Text("30 days").tag(30)
                    Text("7 days").tag(7)
                }
                Text("Only audio of transcribed recordings is deleted. Transcripts are always kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Startup") {
                Toggle("Open ZoomScribe at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                LabeledContent("Start or stop recording") { Text(HotKey.displayString) }
            }
            if model.updater.isConfigured {
                Section("Updates") {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { model.updater.automaticallyChecks }, set: { model.updater.automaticallyChecks = $0 }))
                    Button("Check Now") { model.updater.checkForUpdates() }
                }
            }
            Section {
                LabeledContent("Version") {
                    Text("\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"))")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Recordings, transcripts, vocabulary and corrections are kept here."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.changeStorageFolder(to: url)
    }
}

// MARK: - Transcription

struct TranscriptionSettings: View {
    @EnvironmentObject var transcription: TranscriptionService
    @State private var downloading: [WhisperModel: Double] = [:]
    @State private var refresh = 0

    static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("de", "German"), ("fr", "French"), ("es", "Spanish"), ("it", "Italian"),
        ("nl", "Dutch"), ("pt", "Portuguese"), ("sv", "Swedish"), ("pl", "Polish"), ("hi", "Hindi"),
        ("ta", "Tamil"), ("si", "Sinhala"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"),
    ]

    var body: some View {
        Form {
            Section("After each recording") {
                Toggle("Transcribe automatically", isOn: $transcription.autoTranscribe)
                Picker("Model", selection: $transcription.defaultModelRaw) {
                    ForEach(WhisperModel.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Language", selection: $transcription.language) {
                    ForEach(Self.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                if transcription.language != "en" && transcription.defaultModel.isEnglishOnly {
                    Text("The quick model only knows English, so the careful model is used for \(Self.languages.first { $0.code == transcription.language }?.name ?? "this language").")
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField("Usual topic", text: $transcription.topic, prompt: Text("e.g. Weekly product sync"))
                Text("A short description helps Whisper with context. Names and jargon go in Vocabulary.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Models (stored on this Mac)") {
                ForEach(WhisperModel.allCases) { model in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(model.title)
                            Text(model.approximateSize).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let fraction = downloading[model] {
                            ProgressView(value: fraction).frame(width: 120)
                        } else if transcription.models.isDownloaded(model) {
                            Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Button("Delete") {
                                try? transcription.models.delete(model)
                                refresh += 1
                            }
                        } else {
                            Button("Download") { download(model) }
                        }
                    }
                    .id("\(model.rawValue)-\(refresh)")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func download(_ model: WhisperModel) {
        downloading[model] = 0
        Task {
            do {
                try await transcription.models.download(model) { fraction in
                    Task { @MainActor in downloading[model] = fraction }
                }
            } catch {
                transcription.lastError = "Download failed: \(error.localizedDescription)"
            }
            downloading[model] = nil
            refresh += 1
        }
    }
}

// MARK: - Vocabulary

struct VocabularySettings: View {
    @EnvironmentObject var model: AppModel
    @State private var terms: [EditableTerm] = []
    @State private var selection = Set<EditableTerm.ID>()
    @State private var dirty = false

    struct EditableTerm: Identifiable, Hashable {
        let id = UUID()
        var text: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Names and jargon Whisper tends to mishear. They are given to Whisper before it transcribes.")
                .font(.callout).foregroundStyle(.secondary)
            Table($terms, selection: $selection) {
                TableColumn("Term") { $term in
                    TextField("Term", text: $term.text).onChange(of: term.text) { dirty = true }
                }
            }
            HStack {
                Button { terms.append(EditableTerm(text: "")); dirty = true } label: { Image(systemName: "plus") }
                Button {
                    terms.removeAll { selection.contains($0.id) }
                    dirty = true
                } label: { Image(systemName: "minus") }
                    .disabled(selection.isEmpty)
                Spacer()
                Button("Open File") { NSWorkspace.shared.open(model.store.paths.vocabulary) }
                Button("Save") { save() }.keyboardShortcut("s").disabled(!dirty)
            }
        }
        .padding(20)
        .onAppear(perform: load)
    }

    private func load() {
        terms = Vocabulary.load(model.store.paths.vocabulary).map { EditableTerm(text: $0) }
        dirty = false
    }

    private func save() {
        let kept = terms.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let header = "# One term per line. Names and jargon Whisper tends to mishear.\n"
        try? (header + kept.joined(separator: "\n") + "\n")
            .write(to: model.store.paths.vocabulary, atomically: true, encoding: .utf8)
        load()
    }
}

// MARK: - Corrections

struct CorrectionsSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var rows: [Row] = []
    @State private var selection = Set<Row.ID>()
    @State private var dirty = false

    struct Row: Identifiable, Hashable {
        let id = UUID()
        var wrong: String
        var right: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Known mishearings, fixed after transcription. Whole words, any case. Saved transcripts update the next time they are opened or edited.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Table($rows, selection: $selection) {
                TableColumn("Heard as") { $row in
                    TextField("Heard as", text: $row.wrong).onChange(of: row.wrong) { dirty = true }
                }
                TableColumn("Should be") { $row in
                    TextField("Should be", text: $row.right).onChange(of: row.right) { dirty = true }
                }
            }
            HStack {
                Button { rows.append(Row(wrong: "", right: "")); dirty = true } label: { Image(systemName: "plus") }
                Button {
                    rows.removeAll { selection.contains($0.id) }
                    dirty = true
                } label: { Image(systemName: "minus") }
                    .disabled(selection.isEmpty)
                Spacer()
                Button("Open File") { NSWorkspace.shared.open(model.store.paths.corrections) }
                Button("Save") { save() }.keyboardShortcut("s").disabled(!dirty)
            }
        }
        .padding(20)
        .onAppear(perform: load)
    }

    private func load() {
        rows = Corrections.load(model.store.paths.corrections).map { Row(wrong: $0.wrong, right: $0.right) }
        dirty = false
    }

    private func save() {
        let kept = rows.map { Correction($0.wrong.trimmingCharacters(in: .whitespaces), $0.right.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.wrong.isEmpty }
        try? Corrections.serialize(kept).write(to: model.store.paths.corrections, atomically: true, encoding: .utf8)
        model.correctionsChanged()
        load()
    }
}
