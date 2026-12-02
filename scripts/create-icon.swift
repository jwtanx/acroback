import AppKit
import Foundation

let scriptRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let outputURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Acroback.icns")
let iconsetURL = outputURL.deletingPathExtension().appendingPathExtension("iconset")
let sourceURL = scriptRoot.appendingPathComponent("assets/Acroback.svg")
let fileManager = FileManager.default

guard let vectorIcon = NSImage(contentsOf: sourceURL) else {
    throw NSError(domain: "AcrobackIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not load \(sourceURL.path)"])
}

try? fileManager.removeItem(at: iconsetURL)
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let iconSizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

for (name, size) in iconSizes {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "AcrobackIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create \(size)px icon bitmap"])
    }

    bitmap.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()
    vectorIcon.draw(
        in: NSRect(x: 0, y: 0, width: size, height: size),
        from: NSRect(origin: .zero, size: vectorIcon.size),
        operation: .sourceOver,
        fraction: 1,
        respectFlipped: false,
        hints: [.interpolation: NSImageInterpolation.high]
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "AcrobackIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not encode \(name)"])
    }
    try png.write(to: iconsetURL.appendingPathComponent(name), options: .atomic)
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", "-o", outputURL.path, iconsetURL.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    throw NSError(domain: "AcrobackIcon", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "iconutil failed to create the ICNS file"])
}

try? fileManager.removeItem(at: iconsetURL)
print("Created \(outputURL.path) from \(sourceURL.lastPathComponent)")
