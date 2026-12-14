// Draws the app icon and writes Support/AppIcon.icns.
//   swift scripts/make-icon.swift
import AppKit

let sizes = [16, 32, 64, 128, 256, 512, 1024]
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS icon grid: 824/1024 body with rounded corners.
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
    NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.98, alpha: 1),
                        NSColor(calibratedRed: 0.38, green: 0.20, blue: 0.86, alpha: 1)])!
        .draw(in: path, angle: -60)
    // Waveform bars.
    let heights: [CGFloat] = [0.22, 0.42, 0.68, 0.48, 0.80, 0.56, 0.34, 0.60, 0.28]
    let barWidth = body.width * 0.055
    let gap = body.width * 0.035
    let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
    var x = body.midX - total / 2
    NSColor.white.setFill()
    for h in heights {
        let height = body.height * 0.62 * h
        let bar = NSRect(x: x, y: body.midY - height / 2 + body.height * 0.06, width: barWidth, height: height)
        NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        x += barWidth + gap
    }
    // Text lines under the waveform: "transcript".
    NSColor.white.withAlphaComponent(0.55).setFill()
    for (i, w) in [0.50, 0.34].enumerated() {
        let line = NSRect(x: body.midX - body.width * w / 2, y: body.minY + body.height * (0.17 - Double(i) * 0.075),
                          width: body.width * w, height: body.height * 0.035)
        NSBezierPath(roundedRect: line, xRadius: line.height / 2, yRadius: line.height / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in sizes {
    if size <= 512 { try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png")) }
    if size >= 32 { try draw(size).write(to: set.appendingPathComponent("icon_\(size / 2)x\(size / 2)@2x.png")) }
}
let out = URL(fileURLWithPath: "Support/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", out.path]
try iconutil.run()
iconutil.waitUntilExit()
print(iconutil.terminationStatus == 0 ? "Wrote \(out.path)" : "iconutil failed")
