import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Conversion and file-size tools backed by the image, text, and PDF APIs shipped with macOS.
/// Office document formats are intentionally not included: PDFKit and Foundation do not provide
/// faithful DOCX, XLSX, or PPTX conversion.
public enum AcrobackPDFConversion {
    public enum Failure: LocalizedError {
        case invalidPDF
        case emptyPDF
        case invalidPageSize
        case pageTooLarge(Int)
        case imageDecodeFailed(Int)
        case imageEncodeFailed(Int)
        case outputCreationFailed
        case textLayoutFailed
        case invalidOptions

        public var errorDescription: String? {
            switch self {
            case .invalidPDF: "Could not open the PDF."
            case .emptyPDF: "The PDF has no pages."
            case .invalidPageSize: "The page size or resolution is invalid."
            case .pageTooLarge(let page): "Page \(page) is too large at this resolution. Lower the resolution and try again."
            case .imageDecodeFailed(let image): "Could not read image \(image)."
            case .imageEncodeFailed(let page): "Could not encode page \(page)."
            case .outputCreationFailed: "Could not create the converted PDF."
            case .textLayoutFailed: "Could not lay out the text in a PDF page."
            case .invalidOptions: "The conversion or compression options are invalid."
            }
        }
    }

    public enum PageImageFormat: Sendable {
        case png
        case jpeg
        case tiff
    }

    public struct ImageExportOptions: Sendable {
        /// Output pixels per PDF point. 150 dpi is suitable for screen sharing and ordinary printing.
        public var dpi: Double
        /// Used only for JPEG output, between 0 and 1.
        public var jpegQuality: Double

        public init(dpi: Double = 150, jpegQuality: Double = 0.85) {
            self.dpi = dpi
            self.jpegQuality = jpegQuality
        }
    }

    public enum CompressionMode: Sendable {
        /// Re-serializes with PDFKit. This can tidy a file, but does not promise a smaller result.
        case pdfKitRewrite
        /// Lets PDFKit re-encode embedded images as JPEG and optimize them for screen display.
        /// Text, page structure, links, forms, comments, and other PDF objects are retained, but
        /// image re-encoding or downsampling may be lossy.
        case pdfKitImageOptimization
        /// Renders each page to a JPEG and rebuilds the PDF. This usually reduces scan-heavy PDFs,
        /// and destructively flattens text, forms, links, comments, and other PDF objects into page images.
        case rasterized(dpi: Double, jpegQuality: Double)
    }

    public struct CompressionResult: Sendable {
        public let data: Data
        public let originalByteCount: Int
        public let outputByteCount: Int
        public let isLossy: Bool

        public var bytesSaved: Int { originalByteCount - outputByteCount }
        public var reductionFraction: Double {
            guard originalByteCount > 0 else { return 0 }
            return Double(bytesSaved) / Double(originalByteCount)
        }
    }

    /// Returns PDF text in page order. This uses the PDF's embedded text layer; it does not run OCR.
    public static func extractText(fromPDF data: Data, pageSeparator: String = "\n\n") throws -> String {
        guard let document = PDFDocument(data: data) else { throw Failure.invalidPDF }
        guard document.pageCount > 0 else { throw Failure.emptyPDF }
        return (0..<document.pageCount).compactMap { document.page(at: $0)?.string ?? "" }
            .joined(separator: pageSeparator)
    }

    /// Exports every PDF page as an independent PNG, JPEG, or TIFF image.
    public static func pagesAsImages(
        fromPDF data: Data,
        format: PageImageFormat,
        options: ImageExportOptions = .init()
    ) throws -> [Data] {
        guard options.dpi.isFinite, options.dpi > 0,
              options.jpegQuality.isFinite, (0...1).contains(options.jpegQuality) else {
            throw Failure.invalidOptions
        }
        guard let document = PDFDocument(data: data) else { throw Failure.invalidPDF }
        guard document.pageCount > 0 else { throw Failure.emptyPDF }

        return try (0..<document.pageCount).map { index in
            guard let page = document.page(at: index) else { throw Failure.imageDecodeFailed(index + 1) }
            let bounds = page.bounds(for: .cropBox)
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
                throw Failure.invalidPageSize
            }
            let width = bounds.width * options.dpi / 72
            let height = bounds.height * options.dpi / 72
            guard width.isFinite, height.isFinite, width * height <= 100_000_000 else {
                throw Failure.pageTooLarge(index + 1)
            }
            let size = NSSize(width: ceil(width), height: ceil(height))
            let image = page.thumbnail(of: size, for: .cropBox)
            var proposedRect = CGRect(origin: .zero, size: image.size)
            guard let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil),
                  let type = imageType(for: format) else {
                throw Failure.imageDecodeFailed(index + 1)
            }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else {
                throw Failure.imageEncodeFailed(index + 1)
            }
            var properties: [CFString: Any] = [:]
            if format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = options.jpegQuality }
            CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure.imageEncodeFailed(index + 1) }
            return output as Data
        }
    }

    /// Builds a PDF with one page per supplied raster image. The input data may be any image format
    /// ImageIO on this Mac can decode (commonly PNG, JPEG, TIFF, GIF, and HEIC).
    public static func imagesToPDF(_ images: [Data], dpi: Double = 144) throws -> Data {
        guard !images.isEmpty else { throw Failure.invalidOptions }
        guard dpi.isFinite, dpi > 0 else { throw Failure.invalidOptions }
        let firstImage = try decodeImage(images[0], page: 1)
        let firstPageBox = try imagePageBox(firstImage, dpi: dpi, page: 1)
        let outputURL = temporaryPDFURL()
        defer { try? FileManager.default.removeItem(at: outputURL) }
        var initialMediaBox = firstPageBox
        guard let context = CGContext(outputURL as CFURL, mediaBox: &initialMediaBox, nil) else {
            throw Failure.outputCreationFailed
        }

        for index in images.indices {
            let image = index == 0 ? firstImage : try decodeImage(images[index], page: index + 1)
            let pageBox = try imagePageBox(image, dpi: dpi, page: index + 1)
            context.beginPDFPage([kCGPDFContextMediaBox: pageBox] as CFDictionary)
            context.draw(image, in: pageBox)
            context.endPDFPage()
        }
        context.closePDF()

        guard let result = try? Data(contentsOf: outputURL),
              let verification = PDFDocument(data: result),
              verification.pageCount == images.count,
              (0..<verification.pageCount).allSatisfy({
                  let bounds = verification.page(at: $0)?.bounds(for: .mediaBox) ?? .zero
                  return bounds.width.isFinite && bounds.height.isFinite && bounds.width > 0 && bounds.height > 0
              }) else {
            throw Failure.outputCreationFailed
        }
        return result
    }

    private static func decodeImage(_ data: Data, page: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              pixelWidth.isFinite, pixelHeight.isFinite,
              pixelWidth > 0, pixelHeight > 0 else {
            throw Failure.imageDecodeFailed(page)
        }
        guard pixelWidth * pixelHeight <= 100_000_000 else { throw Failure.pageTooLarge(page) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.imageDecodeFailed(page)
        }
        return image
    }

    private static func imagePageBox(_ image: CGImage, dpi: Double, page: Int) throws -> CGRect {
        let width = CGFloat(image.width) * 72 / CGFloat(dpi)
        let height = CGFloat(image.height) * 72 / CGFloat(dpi)
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              CGFloat(image.width) * CGFloat(image.height) <= 100_000_000 else {
            throw Failure.pageTooLarge(page)
        }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    /// Lays out plain text across US Letter PDF pages using Helvetica at 11 points.
    public static func plainTextToPDF(
        _ text: String,
        pageSize: CGSize = CGSize(width: 612, height: 792),
        margin: CGFloat = 54,
        fontSize: CGFloat = 11
    ) throws -> Data {
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributedText = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        return try attributedTextToPDF(attributedText, pageSize: pageSize, margin: margin)
    }

    /// Reads a Rich Text Format (.rtf) document using Foundation and lays it out as a PDF.
    public static func rtfToPDF(_ rtfData: Data, pageSize: CGSize = CGSize(width: 612, height: 792), margin: CGFloat = 54) throws -> Data {
        guard let richText = try? NSAttributedString(
            data: rtfData,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        ) else { throw Failure.textLayoutFailed }
        return try attributedTextToPDF(richText, pageSize: pageSize, margin: margin)
    }

    /// Exports embedded PDF text as an RTF document. PDF positioning and most original styling are
    /// not represented in the result because PDF text extraction does not preserve reading order.
    public static func pdfToRTF(_ pdfData: Data) throws -> Data {
        let text = try extractText(fromPDF: pdfData)
        let document = NSAttributedString(string: text)
        return try document.data(
            from: NSRange(location: 0, length: document.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
    }

    /// Produces a re-serialized or rasterized PDF and reports actual input/output byte counts.
    public static func compressPDF(_ data: Data, mode: CompressionMode) throws -> CompressionResult {
        guard let document = PDFDocument(data: data) else { throw Failure.invalidPDF }
        guard document.pageCount > 0 else { throw Failure.emptyPDF }

        let output: Data
        let isLossy: Bool
        switch mode {
        case .pdfKitRewrite:
            guard let rewritten = document.dataRepresentation() else { throw Failure.outputCreationFailed }
            output = rewritten
            isLossy = false
        case .pdfKitImageOptimization:
            let options: [PDFDocumentWriteOption: Any] = [
                .saveImagesAsJPEGOption: true,
                .optimizeImagesForScreenOption: true
            ]
            guard let optimized = document.dataRepresentation(options: options) else {
                throw Failure.outputCreationFailed
            }
            output = optimized
            // PDFKit may recompress or downsample embedded image streams, so do not promise lossless output.
            isLossy = true
        case .rasterized(let dpi, let jpegQuality):
            guard dpi.isFinite, dpi > 0, jpegQuality.isFinite, (0...1).contains(jpegQuality) else {
                throw Failure.invalidOptions
            }
            let images = try pagesAsImages(
                fromPDF: data,
                format: .jpeg,
                options: ImageExportOptions(dpi: dpi, jpegQuality: jpegQuality)
            )
            output = try imagesToPDF(images, dpi: dpi)
            isLossy = true
        }
        return CompressionResult(
            data: output,
            originalByteCount: data.count,
            outputByteCount: output.count,
            isLossy: isLossy
        )
    }

    private static func attributedTextToPDF(
        _ attributedText: NSAttributedString,
        pageSize: CGSize,
        margin: CGFloat
    ) throws -> Data {
        guard pageSize.width.isFinite, pageSize.height.isFinite,
              pageSize.width > 0, pageSize.height > 0,
              margin.isFinite, margin >= 0,
              pageSize.width > 2 * margin, pageSize.height > 2 * margin else {
            throw Failure.invalidPageSize
        }
        let outputURL = temporaryPDFURL()
        defer { try? FileManager.default.removeItem(at: outputURL) }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(outputURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw Failure.outputCreationFailed
        }

        // Empty input still produces a valid one-page document.
        let frameSetter = CTFramesetterCreateWithAttributedString(attributedText)
        let totalLength = attributedText.length
        var location = 0
        repeat {
            context.beginPDFPage([kCGPDFContextMediaBox: mediaBox] as CFDictionary)
            let textRect = CGRect(
                x: margin,
                y: margin,
                width: pageSize.width - 2 * margin,
                height: pageSize.height - 2 * margin
            )
            let path = CGPath(rect: textRect, transform: nil)
            let frame = CTFramesetterCreateFrame(frameSetter, CFRange(location: location, length: 0), path, nil)
            CTFrameDraw(frame, context)
            let consumed = CTFrameGetVisibleStringRange(frame).length
            context.endPDFPage()
            if location < totalLength {
                guard consumed > 0 else { throw Failure.textLayoutFailed }
                location += consumed
            }
        } while location < totalLength
        context.closePDF()
        guard let result = try? Data(contentsOf: outputURL), PDFDocument(data: result)?.pageCount ?? 0 > 0 else {
            throw Failure.outputCreationFailed
        }
        return result
    }

    private static func imageType(for format: PageImageFormat) -> CFString? {
        switch format {
        case .png: UTType.png.identifier as CFString
        case .jpeg: UTType.jpeg.identifier as CFString
        case .tiff: UTType.tiff.identifier as CFString
        }
    }

    private static func temporaryPDFURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("acroback-\(UUID().uuidString).pdf")
    }
}
