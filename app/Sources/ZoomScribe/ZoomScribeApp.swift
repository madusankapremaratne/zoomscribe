import SwiftUI

@main
struct ZoomScribeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(model)
                .environmentObject(model.transcription)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("ZoomScribe", id: "library") {
            LibraryView()
                .environmentObject(model)
                .environmentObject(model.transcription)
        }
        .defaultSize(width: 980, height: 640)

        Window("Welcome to ZoomScribe", id: "onboarding") {
            OnboardingView()
                .environmentObject(model)
                .environmentObject(model.transcription)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(model.transcription)
        }
    }
}

/// The menu bar icon. Also opens onboarding on first launch, since the label is the only
/// view that exists as soon as the app starts.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.isRecording ? "record.circle.fill" : "waveform")
            .symbolRenderingMode(model.isRecording ? .multicolor : .monochrome)
            .task {
                if !model.hasCompletedOnboarding { openWindow(id: "onboarding") }
            }
    }
}
