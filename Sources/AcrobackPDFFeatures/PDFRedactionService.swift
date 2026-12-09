import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct PDFRedactionRegion: Sendable {
    public let pageIndex: Int
    public let bounds: CGRect

    public init(pageIndex: Int, bounds: CGRect) {
        self.pageIndex = pageIndex
        self.bounds = bounds
    }
}

public enum PDFRedactionFailure: LocalizedError {
    case invalidPDF
    case documentLocked
    case emptyPDF
    case invalidResolution
    case invalidRegion
    case pageTooLarge(Int)
    case renderingFailed(Int)
    case imageEncodingFailed(Int)
    case sanitizationVerificationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidPDF: "Could not open the PDF for sanitization."
        case .documentLocked: "Unlock the PDF before creating a sanitized copy."
        case .emptyPDF: "The PDF has no pages."
        case .invalidResolution: "The sanitization resolution is invalid."
        case .invalidRegion: "A redaction region is outside the PDF or has invalid dimensions."
        case .pageTooLarge(let page): "Page \(page) is too large to safely rasterize."
        case .renderingFailed(let page): "Could not render page \(page) for sanitization."
        case .imageEncodingFailed(let page): "Could not encode sanitized page \(page)."
        case .sanitizationVerificationFailed: "The sanitized PDF did not pass output verification."
        }
    }
}

/// Rebuilds each page from a lossless raster image. Redaction rectangles are
/// painted into the pixels before a new PDF is written, so covered source
/// objects and their text cannot be recovered from the output.
public enum PDFRedactionService {
    public static func makeSanitizedCopy(
        from sourceData: Data,
        redactions: [PDFRedactionRegion] = [],
        dpi: Double = 300
    ) throws -> Data {
        guard dpi.isFinite, (72...600).contains(dpi) else {
            throw PDFRedactionFailure.invalidResolution
        }
        guard let source = PDFDocument(data: sourceData) else {
            throw PDFRedactionFailure.invalidPDF
        }
        guard !source.isLocked else { throw PDFRedactionFailure.documentLocked }
        guard source.pageCount > 0 else { throw PDFRedactionFailure.emptyPDF }
        guard redactions.allSatisfy({
            $0.pageIndex >= 0 && $0.pageIndex < source.pageCount &&
            $0.bounds.minX.isFinite && $0.bounds.minY.isFinite &&
            $0.bounds.maxX.isFinite && $0.bounds.maxY.isFinite &&
            $0.bounds.width.isFinite && $0.bounds.height.isFinite &&
            $0.bounds.width > 0 && $0.bounds.height > 0
        }) else {
            throw PDFRedactionFailure.invalidRegion
        }

        let pageImages = try AcrobackPDFConversion.pagesAsImages(
            fromPDF: sourceData,
            format: .png,
            options: .init(dpi: dpi)
        )
        let groupedRedactions = Dictionary(grouping: redactions, by: \.pageIndex)
        let sanitizedImages = try pageImages.enumerated().map { index, imageData in
            guard let page = source.page(at: index) else {
                throw PDFRedactionFailure.renderingFailed(index + 1)
            }
            let regions = groupedRedactions[index] ?? []
            guard !regions.isEmpty else { return imageData }
            return try apply(regions, to: imageData, within: page.bounds(for: .cropBox), dpi: dpi, pageNumber: index + 1)
        }

        let output = try AcrobackPDFConversion.imagesToPDF(sanitizedImages, dpi: dpi)
        guard let rebuilt = PDFDocument(data: output),
              rebuilt.pageCount == source.pageCount,
              (0..<rebuilt.pageCount).allSatisfy({ index in
                  guard let page = rebuilt.page(at: index) else { return false }
                  return page.annotations.isEmpty && (page.string ?? "").isEmpty
              }) else {
            throw PDFRedactionFailure.sanitizationVerificationFailed
        }

        let generatedMetadata: Set<String> = ["Producer", "CreationDate", "ModDate"]
        let unexpectedMetadata = (rebuilt.documentAttributes ?? [:]).keys.contains { key in
            !generatedMetadata.contains(String(describing: key.base))
        }
        guard !unexpectedMetadata else {
            throw PDFRedactionFailure.sanitizationVerificationFailed
        }
        return output
    }

    private static func apply(
        _ regions: [PDFRedactionRegion],
        to pngData: Data,
        within pageBounds: CGRect,
        dpi: Double,
        pageNumber: Int
    ) throws -> Data {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              pageBounds.width.isFinite, pageBounds.height.isFinite,
              pageBounds.width > 0, pageBounds.height > 0,
              image.width > 0, image.height > 0,
              image.width * image.height <= 100_000_000 else {
            throw PDFRedactionFailure.pageTooLarge(pageNumber)
        }
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw PDFRedactionFailure.renderingFailed(pageNumber)
        }

        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.interpolationQuality = .none
        context.draw(image, in: imageBounds)
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        context.setFillColor(NSColor.black.cgColor)

        let scaleX = CGFloat(image.width) / pageBounds.width
        let scaleY = CGFloat(image.height) / pageBounds.height
        for region in regions {
            let clipped = region.bounds.insetBy(dx: -72 / dpi, dy: -72 / dpi).intersection(pageBounds)
            guard !clipped.isNull, !clipped.isEmpty else {
                throw PDFRedactionFailure.invalidRegion
            }
            let pixelRect = CGRect(
                x: (clipped.minX - pageBounds.minX) * scaleX,
                y: (clipped.minY - pageBounds.minY) * scaleY,
                width: clipped.width * scaleX,
                height: clipped.height * scaleY
            ).integral.intersection(imageBounds)
            guard !pixelRect.isNull, !pixelRect.isEmpty else {
                throw PDFRedactionFailure.invalidRegion
            }
            context.fill(pixelRect)
        }

        guard let redactedImage = context.makeImage() else {
            throw PDFRedactionFailure.renderingFailed(pageNumber)
        }
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else {
            throw PDFRedactionFailure.imageEncodingFailed(pageNumber)
        }
        CGImageDestinationAddImage(destination, redactedImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PDFRedactionFailure.imageEncodingFailed(pageNumber)
        }
        return encoded as Data
    }
}
