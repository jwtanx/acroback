import AppKit
import Foundation

let outputPath = CommandLine.arguments.dropFirst().first ?? "Acroback.icns"
let outputURL = URL(fileURLWithPath: outputPath)
let iconsetURL = outputURL.deletingPathExtension().appendingPathExtension("iconset")
let fileManager = FileManager.default

try? fileManager.removeItem(at: iconsetURL)
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let iconSizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func makeIcon(size: Int) throws -> Data {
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
        throw NSError(domain: "AcrobackIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create icon bitmap"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high
    let context = graphics.cgContext
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let background = CGPath(roundedRect: canvas.insetBy(dx: 12, dy: 12), cornerWidth: 220, cornerHeight: 220, transform: nil)
    context.addPath(background)
    context.clip()

    let gradientColors = [
        color(0.99, 0.99, 0.98).cgColor,
        color(0.91, 0.92, 0.91).cgColor
    ] as CFArray
    let locations: [CGFloat] = [0, 1]
    guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradientColors, locations: locations) else {
        throw NSError(domain: "AcrobackIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create icon gradient"])
    }
    context.drawLinearGradient(gradient, start: CGPoint(x: 80, y: 940), end: CGPoint(x: 930, y: 70), options: [])

    // Three offset ribbons form a compact, abstract knot with an open center.
    // The shape avoids literal page imagery and remains legible at Finder icon sizes.
    let ink = color(0.075, 0.085, 0.09)
    for angle in [CGFloat(0), 120, 240] {
        context.saveGState()
        context.translateBy(x: 512, y: 512)
        context.rotate(by: angle * .pi / 180)

        let ribbon = NSBezierPath()
        ribbon.lineWidth = 82
        ribbon.lineCapStyle = .round
        ribbon.lineJoinStyle = .round
        ribbon.move(to: NSPoint(x: -24, y: 158))
        ribbon.curve(to: NSPoint(x: 180, y: 14), controlPoint1: NSPoint(x: 10, y: 218), controlPoint2: NSPoint(x: 218, y: 166))
        ribbon.curve(to: NSPoint(x: 48, y: -176), controlPoint1: NSPoint(x: 142, y: -78), controlPoint2: NSPoint(x: 98, y: -186))
        ink.setStroke()
        ribbon.stroke()

        context.restoreGState()
    }

    // A small warm accent anchors the otherwise monochrome mark.
    context.setFillColor(color(0.86, 0.16, 0.19).cgColor)
    context.fillEllipse(in: CGRect(x: 482, y: 482, width: 60, height: 60))

    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "AcrobackIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not encode icon PNG"])
    }
    return png
}

for (name, size) in iconSizes {
    let png = try makeIcon(size: size)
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
print("Created \(outputURL.path)")
