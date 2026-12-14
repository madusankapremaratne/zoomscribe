// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ZoomScribe",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "ZoomScribe", targets: ["ZoomScribe"]),
        .library(name: "ZoomScribeCore", targets: ["ZoomScribeCore"]),
    ],
    targets: [
        // Pure logic: sessions, file formats, transcript rendering. No audio, no UI.
        .target(name: "ZoomScribeCore"),
        // Core Audio process taps, microphone capture, WAV segment writing.
        .target(name: "AudioCapture", dependencies: ["ZoomScribeCore"]),
        // SwiftUI menu bar app. Bundle it with scripts/build-app.sh.
        .executableTarget(name: "ZoomScribe", dependencies: ["ZoomScribeCore", "AudioCapture"]),
        .testTarget(name: "ZoomScribeCoreTests", dependencies: ["ZoomScribeCore"]),
        .testTarget(name: "AudioCaptureTests", dependencies: ["AudioCapture"]),
    ]
)
