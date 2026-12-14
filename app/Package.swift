// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ZoomScribe",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "ZoomScribe", targets: ["ZoomScribe"]),
        .executable(name: "zscli", targets: ["zscli"]),
        .library(name: "ZoomScribeCore", targets: ["ZoomScribeCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", .upToNextMinor(from: "0.18.0")),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", .upToNextMajor(from: "2.6.0")),
    ],
    targets: [
        // Pure logic: sessions, file formats, transcript rendering. No audio, no UI.
        .target(name: "ZoomScribeCore"),
        // Core Audio process taps, microphone capture, WAV segment writing.
        .target(name: "AudioCapture", dependencies: ["ZoomScribeCore"]),
        // On-device speech to text with WhisperKit; merges tracks and writes transcripts.
        .target(name: "Transcription", dependencies: [
            "ZoomScribeCore", .product(name: "WhisperKit", package: "WhisperKit"),
        ]),
        // SwiftUI menu bar app. Bundle it with scripts/build-app.sh.
        .executableTarget(
            name: "ZoomScribe",
            dependencies: ["ZoomScribeCore", "AudioCapture", "Transcription",
                           .product(name: "Sparkle", package: "Sparkle")],
            // Sparkle.framework is embedded in ZoomScribe.app/Contents/Frameworks by build-app.sh.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // Command-line transcription using the same code as the app.
        .executableTarget(name: "zscli", dependencies: ["ZoomScribeCore", "Transcription"]),
        .testTarget(name: "ZoomScribeCoreTests", dependencies: ["ZoomScribeCore"]),
        .testTarget(name: "AudioCaptureTests", dependencies: ["AudioCapture"]),
        .testTarget(name: "TranscriptionTests", dependencies: ["Transcription"]),
    ]
)
