import AppKit
import AudioCapture
import AVFoundation
import SwiftUI
import UserNotifications

/// Permission rows used in onboarding and in Settings.
struct PermissionsPanel: View {
    @State private var micStatus = MicCapture.permission
    @State private var notificationsAllowed: Bool?
    @State private var audioCheck: SystemAudioCheck.Result?
    @State private var checkingAudio = false
    @State private var micLevel: Float = -.infinity
    @State private var micCheck: MicLevelCheck?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            row(icon: "waveform.circle", title: "System Audio Recording",
                detail: "Lets ZoomScribe hear Zoom's audio directly. Required.") {
                switch audioCheck {
                case .working(let peak):
                    Label("Working (test sound at \(Int(peak)) dB)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .silent:
                    VStack(alignment: .trailing, spacing: 4) {
                        Label("Not allowed: recordings would be silent", systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                        Button("Open System Settings") { open("Privacy_ScreenCapture") }
                    }
                case .failed(let reason):
                    VStack(alignment: .trailing, spacing: 4) {
                        Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Button("Try Again") { runAudioCheck() }
                    }
                case nil:
                    Button(checkingAudio ? "Checking…" : "Check") { runAudioCheck() }
                        .disabled(checkingAudio)
                }
            }
            row(icon: "mic.circle", title: "Microphone",
                detail: "Records your side of the call. Optional.") {
                switch micStatus {
                case .authorized:
                    HStack {
                        if micCheck != nil {
                            LevelMeter(label: "", level: micLevel, active: true).frame(width: 90)
                            Button("Stop") { stopMicCheck() }
                        } else {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Button("Test") { startMicCheck() }
                        }
                    }
                case .notDetermined:
                    Button("Allow") {
                        Task {
                            _ = await MicCapture.requestPermission()
                            micStatus = MicCapture.permission
                        }
                    }
                default:
                    VStack(alignment: .trailing, spacing: 4) {
                        Label("Not allowed", systemImage: "xmark.circle").foregroundStyle(.secondary)
                        Button("Open System Settings") { open("Privacy_Microphone") }
                    }
                }
            }
            row(icon: "bell.circle", title: "Notifications",
                detail: "Asks \"Zoom call started, record?\" when a call begins. Optional.") {
                if notificationsAllowed == true {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button(notificationsAllowed == nil ? "Allow" : "Open System Settings") {
                        if notificationsAllowed == nil {
                            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                                Task { @MainActor in await refreshNotifications() }
                            }
                        } else {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    }
                }
            }
        }
        .task { await refreshNotifications() }
        .onDisappear { stopMicCheck() }
    }

    private func row<Trailing: View>(icon: String, title: String, detail: String,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).font(.title).foregroundStyle(.secondary).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }

    private func runAudioCheck() {
        checkingAudio = true
        audioCheck = nil
        Task {
            audioCheck = await SystemAudioCheck.run()
            checkingAudio = false
        }
    }

    private func startMicCheck() {
        let check = MicLevelCheck()
        do {
            try check.start()
            micCheck = check
            Task {
                while micCheck != nil {
                    micLevel = check.takeLevel()
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }
        } catch {
            micCheck = nil
        }
    }

    private func stopMicCheck() {
        micCheck?.stop()
        micCheck = nil
    }

    @MainActor
    private func refreshNotifications() async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: notificationsAllowed = true
        case .denied: notificationsAllowed = false
        default: notificationsAllowed = nil
        }
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
