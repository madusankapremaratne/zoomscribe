// swift-tools-version:5.10
import Foundation
import PackageDescription

// The Info.plist is embedded in the binary so macOS can show the
// "System Audio Recording" permission prompt with a usage description.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
    name: "tapspike",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "tapspike",
            path: "Sources/tapspike",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", "\(root)/Support/Info.plist"]),
            ]
        ),
    ]
)
