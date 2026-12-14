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
            Image(systemName: model.isRecording ? "record.circle.fill" : "waveform")
                .symbolRenderingMode(model.isRecording ? .multicolor : .monochrome)
        }
        .menuBarExtraStyle(.window)

        Window("ZoomScribe", id: "library") {
            LibraryView()
                .environmentObject(model)
                .environmentObject(model.transcription)
        }
        .defaultSize(width: 980, height: 640)
    }
}
