import AppKit
import PDFKit

private let maximumImageExportPixelCount: CGFloat = 100_000_000

private enum ImageExportFailure: LocalizedError {
    case invalidPage(Int)
    case invalidPageSize(Int)
    case bitmapCreation(Int)
    case contextCreation(Int)
    case imageEncoding(Int)

    var errorDescription: String? {
        switch self {
        case .invalidPage(let page): "Could not read page \(page)."
        case .invalidPageSize(let page): "Page \(page) is too large at this resolution. Lower the export resolution and try again."
        case .bitmapCreation(let page): "Could not allocate an image for page \(page). Lower the export resolution and try again."
        case .contextCreation(let page): "Could not create a drawing context for page \(page)."
        case .imageEncoding(let page): "Could not encode page \(page) as the selected image format."
        }
    }
}

@MainActor
extension EditorModel {
    func presentImageExport() {
        guard let document, document.pageCount > 0 else { return }
        activeSheet = .exportImages
    }

    func exportImages(to folder: URL, format: ImageExportFormat, dpi: Int, quality: Double, selectedPageOnly: Bool) {
        guard let document, document.pageCount > 0 else { return }
        let didStartAccessing = folder.startAccessingSecurityScopedResource()
        defer { if didStartAccessing { folder.stopAccessingSecurityScopedResource() } }

        let dpiValue = max(36, min(600, dpi))
        let scale = CGFloat(dpiValue) / 72
        let indices: [Int] = selectedPageOnly ? [selectedPage] : Array(0..<document.pageCount)
        do {
            for index in indices {
                guard let page = document.page(at: index) else { throw ImageExportFailure.invalidPage(index + 1) }
                let bounds = page.bounds(for: .mediaBox)
                let pixelWidth = ceil(bounds.width * scale)
                let pixelHeight = ceil(bounds.height * scale)
                let pixelCount = pixelWidth * pixelHeight
                guard bounds.width.isFinite, bounds.height.isFinite,
                      pixelWidth.isFinite, pixelHeight.isFinite,
                      pixelCount.isFinite, pixelCount <= maximumImageExportPixelCount,
                      pixelWidth >= 1, pixelHeight >= 1,
                      pixelWidth < CGFloat(Int.max), pixelHeight < CGFloat(Int.max) else {
                    throw ImageExportFailure.invalidPageSize(index + 1)
                }
                let size = NSSize(width: pixelWidth, height: pixelHeight)
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                                 pixelsWide: Int(pixelWidth),
                                                 pixelsHigh: Int(pixelHeight),
                                                 bitsPerSample: 8,
                                                 samplesPerPixel: 4,
                                                 hasAlpha: true,
                                                 isPlanar: false,
                                                 colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0,
                                                 bitsPerPixel: 0) else {
                    throw ImageExportFailure.bitmapCreation(index + 1)
                }
                rep.size = size
                guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
                    throw ImageExportFailure.contextCreation(index + 1)
                }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphicsContext
                graphicsContext.imageInterpolation = .high
                NSColor.white.setFill()
                NSRect(origin: .zero, size: size).fill()
                let context = graphicsContext.cgContext
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context)
                NSGraphicsContext.restoreGraphicsState()
                var properties: [NSBitmapImageRep.PropertyKey: Any] = [:]
                if format == .jpeg { properties[.compressionFactor] = min(1, max(0.1, quality)) }
                guard let data = rep.representation(using: format.bitmapType, properties: properties) else {
                    throw ImageExportFailure.imageEncoding(index + 1)
                }
                let output = folder.appendingPathComponent(String(format: "page-%03d.%@", index + 1, format.fileExtension))
                try data.write(to: output, options: .atomic)
            }
            status = "Exported \(indices.count) page image(s) to \(folder.lastPathComponent)"
        } catch { status = "Image export failed: \(error.localizedDescription)" }
    }
}
