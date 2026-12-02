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
        color(0.58, 0.04, 0.10).cgColor,
        color(0.88, 0.09, 0.13).cgColor,
        color(0.96, 0.25, 0.17).cgColor
    ] as CFArray
    let locations: [CGFloat] = [0, 0.56, 1]
    guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradientColors, locations: locations) else {
        throw NSError(domain: "AcrobackIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create icon gradient"])
    }
    context.drawLinearGradient(gradient, start: CGPoint(x: 100, y: 940), end: CGPoint(x: 940, y: 80), options: [])

    // A subtle highlight gives the red tile depth while keeping the mark legible at small sizes.
    context.setFillColor(color(1, 1, 1, 0.07).cgColor)
    context.fillEllipse(in: CGRect(x: -150, y: 670, width: 690, height: 500))

    let page = NSBezierPath(roundedRect: CGRect(x: 194, y: 124, width: 636, height: 776), xRadius: 54, yRadius: 54)
    let pageShadow = NSShadow()
    pageShadow.shadowColor = color(0.19, 0.015, 0.035, 0.28)
    pageShadow.shadowBlurRadius = 28
    pageShadow.shadowOffset = NSSize(width: 0, height: -12)
    pageShadow.set()
    color(1, 0.995, 0.98).setFill()
    page.fill()
    NSShadow().set()

    // Folded page corner, distinct from Adobe's ribbon mark.
    let fold = NSBezierPath()
    fold.move(to: NSPoint(x: 666, y: 900))
    fold.line(to: NSPoint(x: 830, y: 736))
    fold.line(to: NSPoint(x: 666, y: 736))
    fold.close()
    color(0.91, 0.90, 0.90).setFill()
    fold.fill()

    let title = "PDF" as NSString
    let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 182, weight: .heavy),
        .foregroundColor: color(0.78, 0.055, 0.115)
    ]
    let titleSize = title.size(withAttributes: titleAttributes)
    title.draw(at: NSPoint(x: (1024 - titleSize.width) / 2, y: 506), withAttributes: titleAttributes)

    let lineSpecs: [(CGFloat, CGFloat, NSColor)] = [
        (324, 418, color(0.88, 0.16, 0.18)),
        (382, 438, color(0.80, 0.81, 0.83)),
        (440, 322, color(0.80, 0.81, 0.83))
    ]
    for (y, width, strokeColor) in lineSpecs {
        let line = NSBezierPath()
        line.lineWidth = 24
        line.lineCapStyle = .round
        line.move(to: NSPoint(x: 300, y: y))
        line.line(to: NSPoint(x: 300 + width, y: y))
        strokeColor.setStroke()
        line.stroke()
    }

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
