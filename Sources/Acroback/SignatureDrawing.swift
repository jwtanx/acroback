import AppKit
import CoreGraphics

struct SignaturePoint: Codable {
    var x: CGFloat
    var y: CGFloat
}

struct SignatureStroke: Codable, Identifiable {
    var id = UUID()
    var points: [SignaturePoint]
}

struct SavedSignature: Codable, Identifiable {
    var id = UUID()
    var name: String
    var strokes: [SignatureStroke]
}

func renderSignature(_ strokes: [SignatureStroke]) -> CGImage? {
    let width = 1440
    let height = 420
    guard strokes.contains(where: { !$0.points.isEmpty }),
          let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.setStrokeColor(NSColor.black.cgColor)
    context.setFillColor(NSColor.black.cgColor)
    context.setLineWidth(14)
    context.setLineCap(.round)
    context.setLineJoin(.round)

    for stroke in strokes where !stroke.points.isEmpty {
        let points = stroke.points.map {
            CGPoint(x: CGFloat($0.x) * CGFloat(width), y: (1 - CGFloat($0.y)) * CGFloat(height))
        }
        if points.count == 1, let point = points.first {
            context.fillEllipse(in: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
        } else {
            let path = CGMutablePath()
            path.addLines(between: points)
            context.addPath(path)
            context.strokePath()
        }
    }
    return context.makeImage()
}
