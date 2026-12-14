import AppKit
import AudioCapture
import AVFoundation
import Foundation
import ServiceManagement
import SwiftUI
import Transcription
import ZoomScribeCore

/// App state shared by the menu bar panel, notifications and the global shortcut.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable { case idle, starting, recording }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = RecorderStatus()
    @Published private(set) var meetingInProgress = false
    @Published private(set) var recentSessions: [Session] = []
    @Published private(set) var allSessions: [Session] = []
    @Published var selectedSessionID: String?
    /// Bumped when transcripts change on disk, so open transcript views reload.
    @Published private(set) var transcriptsVersion = 0
    private var searchCache: [String: String] = [:]
    @Published private(set) var currentSession: Session?
    @Published var message: String?
    @Published var showConsentPrompt = false

    @AppStorage("recordMicrophone") var recordMicrophone = true
    @AppStorage("skipConsentPrompt") var skipConsentPrompt = false
    @AppStorage("segmentSeconds") var segmentSeconds = 300
    @AppStorage("notifyOnMeeting") var notifyOnMeeting = true
    @AppStorage("keepAudioDays") var keepAudioDays = 0 { didSet { applyRetention() } }
    @AppStorage("hasCompletedOnboarding") var hasCompletedOnboarding = false
    @Published var openAtLoginRequested = false

    let store: SessionStore
    let transcription: TranscriptionService
    let updater = Updater()
    private var recorder: CallRecorder?
    private let detector = MeetingDetector()
    private let notifier = Notifier()
    private var hotKey: HotKey?

    static let consentMessage = """
        Heads up: I'm recording the audio of this call so I can make a transcript for my notes. \
        It stays on my computer. Let me know if you'd rather I didn't.
        """

    /// Set in Settings; read at launch. Empty means ~/ZoomScribe or $ZOOMSCRIBE_HOME.
    static var storageFolderOverride: URL? {
        UserDefaults.standard.string(forKey: "storageFolder").flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    init(store: SessionStore? = nil) {
        let store = store ?? SessionStore(paths: ZoomScribePaths(home: Self.storageFolderOverride))
        self.store = store
        transcription = TranscriptionService(store: store)
        store.paths.ensureDefaultFiles()
        let recovered = store.recoverInterrupted()
        if !recovered.isEmpty {
            message = "Recovered \(recovered.count) recording\(recovered.count == 1 ? "" : "s") interrupted by a crash or quit."
        }
        reloadSessions()
        applyRetention()

        detector.onChange = { [weak self] active in
            MainActor.assumeIsolated { self?.meetingChanged(active) }
        }
        detector.start()

        notifier.onAction = { [weak self] action in
            MainActor.assumeIsolated {
                switch action {
                case .record: self?.start()
                case .stop: self?.stop()
                }
            }
        }
        notifier.setUp()

        transcription.onFinished = { [weak self] sessionID in
            guard let self else { return }
            self.reloadSessions()
            self.transcriptsVersion += 1
            if let session = self.store.all().first(where: { $0.id == sessionID }) {
                if session.metadata.state == .transcribed {
                    self.notifier.post(title: "Transcript ready", body: session.metadata.title)
                } else if let error = session.metadata.error {
                    self.message = error
                }
            }
        }

        hotKey = HotKey { [weak self] in
            MainActor.assumeIsolated { self?.toggleFromShortcut() }
        }
    }

    var isRecording: Bool { phase == .recording }

    func reloadSessions() {
        allSessions = store.all()
        recentSessions = Array(allSessions.prefix(6))
        searchCache.removeAll()
    }

    /// Transcript text used by search in the main window (cached until the next reload).
    func searchText(for session: Session) -> String {
        if let cached = searchCache[session.id] { return cached }
        let text = (try? String(contentsOf: session.transcriptText, encoding: .utf8)) ?? ""
        searchCache[session.id] = text
        return text
    }

    // MARK: - Recording

    /// Start button in the panel: show the consent reminder first unless turned off.
    func requestStart() {
        if skipConsentPrompt { start() } else { showConsentPrompt = true }
    }

    func start() {
        guard phase == .idle else { return }
        showConsentPrompt = false
        phase = .starting
        Task { await startRecording() }
    }

    private func startRecording() async {
        var withMic = recordMicrophone
        if withMic {
            switch MicCapture.permission {
            case .authorized: break
            case .notDetermined: withMic = await MicCapture.requestPermission()
            default: withMic = false
            }
            if !withMic {
                message = "Microphone access is off, so only the other participants are recorded. "
                    + "Turn it on in System Settings, Privacy & Security, Microphone."
            }
        }
        do {
            let session = try store.create(tracks: withMic ? [.others, .me] : [.others])
            let recorder = try CallRecorder(session: session, recordMicrophone: withMic,
                                            segmentSeconds: max(30, segmentSeconds))
            recorder.onStatus = { [weak self] status in
                MainActor.assumeIsolated { self?.status = status }
            }
            recorder.onEvent = { [weak self] event in
                MainActor.assumeIsolated { self?.message = event }
            }
            recorder.start()
            self.recorder = recorder
            currentSession = session
            status = RecorderStatus()
            phase = .recording
            reloadSessions()
        } catch {
            phase = .idle
            message = "Could not start recording: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard phase == .recording, let recorder, var session = currentSession else { return }
        let summary = recorder.stop()
        self.recorder = nil
        session.metadata.state = .recorded
        session.metadata.endedAt = Date()
        session.metadata.durationSeconds = summary.wallSeconds
        if !summary.errors.isEmpty { session.metadata.error = summary.errors.joined(separator: "\n") }
        try? store.save(session)
        currentSession = nil
        phase = .idle
        message = "Saved \(formatDuration(summary.wallSeconds)) to \(session.id)."
        if transcription.autoTranscribe { transcription.enqueue(session) }
        if summary.othersSeconds - summary.paddedSeconds < 1 {
            message! += " No meeting audio was captured. Check that ZoomScribe is allowed under "
                + "System Settings, Privacy & Security, Screen & System Audio Recording."
        }
        reloadSessions()
    }

    func toggle() {
        isRecording ? stop() : requestStart()
    }

    private func toggleFromShortcut() {
        if isRecording {
            stop()
            notifier.post(title: "Recording stopped", body: message ?? "")
        } else {
            start()
            notifier.post(title: "Recording started", body: "Tell everyone on the call that you are recording.")
        }
    }

    // MARK: - Meeting detection

    private func meetingChanged(_ active: Bool) {
        meetingInProgress = active
        if active, phase == .idle, notifyOnMeeting {
            notifier.postMeetingStarted()
        } else if !active, isRecording {
            notifier.postMeetingEnded()
        }
    }

    // MARK: - Helpers

    func copyConsentMessage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.consentMessage, forType: .string)
        message = "Consent message copied. Paste it into the Zoom chat."
    }

    func reveal(_ session: Session) {
        NSWorkspace.shared.activateFileViewerSelecting([session.folder])
    }

    func transcribe(_ session: Session, model: WhisperModel? = nil) {
        transcription.enqueue(session, model: model)
        reloadSessions()
    }

    func hasTranscript(_ session: Session) -> Bool {
        FileManager.default.fileExists(atPath: session.transcriptMarkdown.path)
    }

    func openTranscript(_ session: Session) {
        NSWorkspace.shared.open(session.transcriptMarkdown)
    }

    func copyTranscript(_ session: Session) {
        guard let text = (try? String(contentsOf: session.transcriptText, encoding: .utf8))
            ?? (try? String(contentsOf: session.transcriptMarkdown, encoding: .utf8)) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        message = "Transcript copied."
    }

    // MARK: - Settings

    func applyRetention() {
        let cleaned = store.deleteAudio(olderThan: keepAudioDays)
        if !cleaned.isEmpty { reloadSessions() }
    }

    func correctionsChanged() {
        transcriptsVersion += 1
    }

    /// Switches the recordings folder. The app relaunches to pick it up.
    func changeStorageFolder(to url: URL) {
        UserDefaults.standard.set(url.path, forKey: "storageFolder")
        guard !isRecording else {
            message = "The new folder is used after the current recording, when ZoomScribe restarts."
            return
        }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
        if openAtLoginRequested { try? SMAppService.mainApp.register() }
    }

    func openSessionsFolder() {
        try? FileManager.default.createDirectory(at: store.paths.sessions, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.paths.sessions)
    }
}

func formatDuration(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}
