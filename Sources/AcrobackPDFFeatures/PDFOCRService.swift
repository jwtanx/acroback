import AppKit
import Foundation
import PDFKit
import Vision

/// Public entry points for OCR features used by the app and its test suite.
public enum AcrobackOCR {
    /// Creates an in-memory searchable copy, leaving the source data unchanged.
    public static func makeSearchableCopy(from data: Data) async throws -> Data {
        try await PDFOCRService.makeSearchableCopy(data: data)
    }

    /// Writes a searchable copy and validates it before installing the result.
    public static func writeSearchableCopy(
        data: Data,
        to destinationURL: URL,
        protectingSourceAt sourceURL: URL? = nil
    ) async throws {
        _ = try await PDFOCRService.writeSearchableCopy(
            data: data,
            to: destinationURL,
            protectingSourceAt: sourceURL
        )
    }

    /// Recognizes text on every page and returns it in page order.
    public static func extractText(from data: Data) async throws -> String {
        try await PDFOCRService.recognize(data: data).text
    }
}

/// Offline, full-document OCR for PDF files. The service reads a private copy
/// of the PDF bytes and never mutates the source document.
///
/// Bounding boxes are normalized to the rendered page image: the origin is at
/// the bottom-left, and both dimensions range from 0 to 1. This representation
/// remains stable across different page sizes and is suitable for mapping into
/// a viewer's rendered page bounds.
enum PDFOCRService {
    typealias ProgressHandler = @Sendable (PDFOCRProgress) -> Void

    /// Returns a new PDF with PDFKit's OCR text saved into the document.
    /// The input bytes remain untouched; the caller can present the returned
    /// bytes in a Save dialog or write them to a destination of its choice.
    static func makeSearchableCopy(data: Data) async throws -> Data {
        let cancellation = PDFOCRCancellationFlag()

        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                if cancellation.isCancelled {
                    throw CancellationError()
                }
                guard let document = PDFDocument(data: data) else {
                    throw PDFOCRError.invalidPDF
                }
                let originalPageCount = document.pageCount
                guard originalPageCount > 0 else {
                    throw PDFOCRError.emptyPDF
                }

                let options: [PDFDocumentWriteOption: Any] = [
                    .saveTextFromOCROption: true
                ]
                guard let output = document.dataRepresentation(options: options), !output.isEmpty else {
                    throw PDFOCRError.couldNotCreateSearchablePDF
                }
                guard let outputDocument = PDFDocument(data: output) else {
                    throw PDFOCRError.outputValidationFailed("The generated file could not be opened as a PDF.")
                }
                guard outputDocument.pageCount == originalPageCount else {
                    throw PDFOCRError.outputValidationFailed(
                        "The generated PDF has \(outputDocument.pageCount) pages; expected \(originalPageCount)."
                    )
                }
                if cancellation.isCancelled {
                    throw CancellationError()
                }
                return output
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Creates, validates, and atomically installs a searchable PDF copy at
    /// `destinationURL`. If a source URL is known, pass it to prevent replacing
    /// the source accidentally. The temporary output is created in the
    /// destination directory so the final rename stays on the same volume.
    static func writeSearchableCopy(
        data: Data,
        to destinationURL: URL,
        protectingSourceAt sourceURL: URL? = nil
    ) async throws -> PDFOCRSearchableCopy {
        let cancellation = PDFOCRCancellationFlag()

        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                if cancellation.isCancelled {
                    throw CancellationError()
                }
                try Self.ensureDistinctSourceAndDestination(sourceURL, destinationURL)

                guard let sourceDocument = PDFDocument(data: data) else {
                    throw PDFOCRError.invalidPDF
                }
                let originalPageCount = sourceDocument.pageCount
                guard originalPageCount > 0 else {
                    throw PDFOCRError.emptyPDF
                }
                let options: [PDFDocumentWriteOption: Any] = [
                    .saveTextFromOCROption: true
                ]
                guard let output = sourceDocument.dataRepresentation(options: options), !output.isEmpty else {
                    throw PDFOCRError.couldNotCreateSearchablePDF
                }
                if cancellation.isCancelled {
                    throw CancellationError()
                }

                return try Self.atomicallyWriteAndValidate(
                    output,
                    to: destinationURL,
                    expectedPageCount: originalPageCount
                )
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    static func writeSearchableCopy(
        from sourceURL: URL,
        to destinationURL: URL
    ) async throws -> PDFOCRSearchableCopy {
        let data = try await readData(from: sourceURL)
        return try await writeSearchableCopy(
            data: data,
            to: destinationURL,
            protectingSourceAt: sourceURL
        )
    }

    static func recognize(
        data: Data,
        configuration: PDFOCRConfiguration = .init(),
        progress: ProgressHandler? = nil
    ) async throws -> PDFOCRDocumentResult {
        let cancellation = PDFOCRCancellationFlag()

        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try recognizeSynchronously(
                    data: data,
                    configuration: configuration,
                    progress: progress,
                    isCancelled: { cancellation.isCancelled }
                )
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    static func recognize(
        fileAt url: URL,
        configuration: PDFOCRConfiguration = .init(),
        progress: ProgressHandler? = nil
    ) async throws -> PDFOCRDocumentResult {
        let data = try await readData(from: url)
        return try await recognize(data: data, configuration: configuration, progress: progress)
    }

    private static func readData(from url: URL) async throws -> Data {
        guard url.isFileURL else {
            throw PDFOCRError.invalidSource(url)
        }
        return try await Task.detached(priority: .utility) {
            do {
                return try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw PDFOCRError.couldNotReadFile(url, underlying: error.localizedDescription)
            }
        }.value
    }

    private static func recognizeSynchronously(
        data: Data,
        configuration: PDFOCRConfiguration,
        progress: ProgressHandler?,
        isCancelled: () -> Bool
    ) throws -> PDFOCRDocumentResult {
        guard configuration.dpi.isFinite, configuration.dpi > 0,
              configuration.maximumPagePixelCount > 0,
              configuration.minimumTextHeight.isFinite,
              configuration.minimumTextHeight >= 0,
              configuration.minimumTextHeight <= 1 else {
            throw PDFOCRError.invalidConfiguration
        }

        guard let document = PDFDocument(data: data) else {
            throw PDFOCRError.invalidPDF
        }

        let pageCount = document.pageCount
        guard pageCount > 0 else {
            throw PDFOCRError.emptyPDF
        }

        var pages: [PDFOCRPageResult] = []
        pages.reserveCapacity(pageCount)

        for pageIndex in 0..<pageCount {
            if isCancelled() {
                throw CancellationError()
            }
            guard let page = document.page(at: pageIndex) else {
                throw PDFOCRError.couldNotReadPage(pageIndex)
            }

            let pageBounds = page.bounds(for: .mediaBox)
            guard pageBounds.width.isFinite, pageBounds.height.isFinite,
                  pageBounds.width > 0, pageBounds.height > 0 else {
                throw PDFOCRError.invalidPageBounds(pageIndex)
            }

            guard let image = renderedImage(
                for: page,
                pageBounds: pageBounds,
                dpi: configuration.dpi,
                maximumPixelCount: configuration.maximumPagePixelCount
            ) else {
                throw PDFOCRError.couldNotRenderPage(pageIndex)
            }

            let lines = try recognizeLines(
                in: image,
                configuration: configuration,
                pageIndex: pageIndex
            )
            pages.append(PDFOCRPageResult(
                pageIndex: pageIndex,
                pageLabel: page.label,
                pixelWidth: image.width,
                pixelHeight: image.height,
                lines: lines
            ))
            progress?(PDFOCRProgress(completedPages: pageIndex + 1, totalPages: pageCount))
        }

        return PDFOCRDocumentResult(pages: pages)
    }

    private static func ensureDistinctSourceAndDestination(
        _ sourceURL: URL?,
        _ destinationURL: URL
    ) throws {
        guard destinationURL.isFileURL else {
            throw PDFOCRError.invalidDestination(destinationURL)
        }
        guard let sourceURL else { return }
        let sourcePath = sourceURL.standardizedFileURL.resolvingSymlinksInPath().path
        let destinationPath = destinationURL.standardizedFileURL.resolvingSymlinksInPath().path
        let sourceAttributes = try? FileManager.default.attributesOfItem(atPath: sourcePath)
        let destinationAttributes = try? FileManager.default.attributesOfItem(atPath: destinationPath)
        let sameFileIdentity: Bool
        if let sourceVolume = sourceAttributes?[.systemNumber] as? NSNumber,
           let destinationVolume = destinationAttributes?[.systemNumber] as? NSNumber,
           let sourceFile = sourceAttributes?[.systemFileNumber] as? NSNumber,
           let destinationFile = destinationAttributes?[.systemFileNumber] as? NSNumber {
            sameFileIdentity = sourceVolume == destinationVolume && sourceFile == destinationFile
        } else {
            sameFileIdentity = false
        }
        if sourcePath == destinationPath || sameFileIdentity {
            throw PDFOCRError.sourceAndDestinationAreSame
        }
    }

    private static func atomicallyWriteAndValidate(
        _ data: Data,
        to destinationURL: URL,
        expectedPageCount: Int
    ) throws -> PDFOCRSearchableCopy {
        let fileManager = FileManager.default
        let directoryURL = destinationURL.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PDFOCRError.destinationDirectoryUnavailable(directoryURL)
        }

        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).ocr-\(UUID().uuidString).tmp"
        )
        defer { try? fileManager.removeItem(at: temporaryURL) }

        do {
            try data.write(to: temporaryURL, options: .atomic)
        } catch {
            throw PDFOCRError.couldNotWriteSearchablePDF(destinationURL, underlying: error.localizedDescription)
        }

        guard let validationDocument = PDFDocument(url: temporaryURL) else {
            throw PDFOCRError.outputValidationFailed("The generated file could not be opened as a PDF.")
        }
        guard validationDocument.pageCount == expectedPageCount else {
            throw PDFOCRError.outputValidationFailed(
                "The generated PDF has \(validationDocument.pageCount) pages; expected \(expectedPageCount)."
            )
        }

        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: destinationURL)
            }
        } catch {
            throw PDFOCRError.couldNotWriteSearchablePDF(destinationURL, underlying: error.localizedDescription)
        }

        return PDFOCRSearchableCopy(url: destinationURL, pageCount: expectedPageCount)
    }

    private static func renderedImage(
        for page: PDFPage,
        pageBounds: CGRect,
        dpi: Double,
        maximumPixelCount: Int
    ) -> CGImage? {
        let pointsToPixels = dpi / 72.0
        var pixelWidth = Double(pageBounds.width) * pointsToPixels
        var pixelHeight = Double(pageBounds.height) * pointsToPixels
        guard pixelWidth.isFinite, pixelHeight.isFinite,
              pixelWidth >= 1, pixelHeight >= 1 else {
            return nil
        }

        let pixelCount = pixelWidth * pixelHeight
        if pixelCount > Double(maximumPixelCount) {
            let downscale = sqrt(Double(maximumPixelCount) / pixelCount)
            pixelWidth *= downscale
            pixelHeight *= downscale
        }

        let requestedSize = CGSize(width: CGFloat(ceil(pixelWidth)), height: CGFloat(ceil(pixelHeight)))
        guard requestedSize.width.isFinite, requestedSize.height.isFinite,
              requestedSize.width > 0, requestedSize.height > 0 else {
            return nil
        }

        let thumbnail = page.thumbnail(of: requestedSize, for: .mediaBox)
        var proposedBounds = CGRect(origin: .zero, size: requestedSize)
        guard let image = thumbnail.cgImage(
            forProposedRect: &proposedBounds,
            context: nil,
            hints: nil
        ), image.width > 0, image.height > 0 else {
            return nil
        }
        return image
    }

    private static func recognizeLines(
        in image: CGImage,
        configuration: PDFOCRConfiguration,
        pageIndex: Int
    ) throws -> [PDFOCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = configuration.recognitionLevel.visionValue
        request.usesLanguageCorrection = configuration.usesLanguageCorrection
        request.minimumTextHeight = Float(configuration.minimumTextHeight)
        if !configuration.recognitionLanguages.isEmpty {
            request.recognitionLanguages = configuration.recognitionLanguages
        }

        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
        } catch {
            throw PDFOCRError.recognitionFailed(pageIndex, underlying: error.localizedDescription)
        }

        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }

            let bounds = observation.boundingBox
            return PDFOCRLine(
                text: text,
                confidence: Double(candidate.confidence),
                normalizedBounds: PDFOCRNormalizedBounds(
                    x: Double(bounds.minX),
                    y: Double(bounds.minY),
                    width: Double(bounds.width),
                    height: Double(bounds.height)
                )
            )
        }.sorted { left, right in
            let verticalDistance = abs(left.normalizedBounds.midY - right.normalizedBounds.midY)
            if verticalDistance > 0.02 {
                return left.normalizedBounds.midY > right.normalizedBounds.midY
            }
            return left.normalizedBounds.minX < right.normalizedBounds.minX
        }
    }
}

struct PDFOCRConfiguration: Sendable {
    enum RecognitionLevel: Sendable {
        case fast
        case accurate

        fileprivate var visionValue: VNRequestTextRecognitionLevel {
            switch self {
            case .fast: .fast
            case .accurate: .accurate
            }
        }
    }

    var recognitionLevel: RecognitionLevel = .accurate
    var recognitionLanguages: [String] = []
    var usesLanguageCorrection = true
    var minimumTextHeight = 0.005
    var dpi = 180.0
    var maximumPagePixelCount = 24_000_000

    init() {}
}

struct PDFOCRDocumentResult: Sendable {
    let pages: [PDFOCRPageResult]

    var pageCount: Int { pages.count }
    var recognizedLineCount: Int { pages.reduce(0) { $0 + $1.lines.count } }
    var text: String { pages.map(\.text).joined(separator: "\n\u{000C}\n") }
}

struct PDFOCRPageResult: Sendable {
    let pageIndex: Int
    let pageLabel: String?
    let pixelWidth: Int
    let pixelHeight: Int
    let lines: [PDFOCRLine]

    var text: String { lines.map(\.text).joined(separator: "\n") }
}

struct PDFOCRLine: Sendable {
    let text: String
    let confidence: Double
    let normalizedBounds: PDFOCRNormalizedBounds
}

struct PDFOCRNormalizedBounds: Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var minX: Double { x }
    var minY: Double { y }
    var midY: Double { y + height / 2 }
}

struct PDFOCRProgress: Sendable {
    let completedPages: Int
    let totalPages: Int

    var fractionCompleted: Double {
        guard totalPages > 0 else { return 1 }
        return Double(completedPages) / Double(totalPages)
    }
}

enum PDFOCRError: Error, LocalizedError, Sendable {
    case invalidConfiguration
    case invalidSource(URL)
    case couldNotReadFile(URL, underlying: String)
    case invalidPDF
    case emptyPDF
    case couldNotReadPage(Int)
    case invalidPageBounds(Int)
    case couldNotRenderPage(Int)
    case recognitionFailed(Int, underlying: String)
    case couldNotCreateSearchablePDF
    case invalidDestination(URL)
    case destinationDirectoryUnavailable(URL)
    case sourceAndDestinationAreSame
    case couldNotWriteSearchablePDF(URL, underlying: String)
    case outputValidationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            "The OCR configuration contains an invalid resolution or text size."
        case let .invalidSource(url):
            "The source must be a local file URL: \(url.absoluteString)"
        case let .couldNotReadFile(url, underlying):
            "Could not read \(url.lastPathComponent): \(underlying)"
        case .invalidPDF:
            "The selected file could not be opened as a PDF."
        case .emptyPDF:
            "The PDF contains no pages to recognize."
        case let .couldNotReadPage(index):
            "Could not read PDF page \(index + 1)."
        case let .invalidPageBounds(index):
            "PDF page \(index + 1) has invalid dimensions."
        case let .couldNotRenderPage(index):
            "Could not render PDF page \(index + 1) for OCR."
        case let .recognitionFailed(index, underlying):
            "OCR failed on PDF page \(index + 1): \(underlying)"
        case .couldNotCreateSearchablePDF:
            "PDFKit could not create an OCR-processed PDF copy."
        case let .invalidDestination(url):
            "The output location is not a local file URL: \(url.absoluteString)"
        case let .destinationDirectoryUnavailable(url):
            "The output folder is not available: \(url.path)"
        case .sourceAndDestinationAreSame:
            "The OCR output must be saved to a different path from the source PDF."
        case let .couldNotWriteSearchablePDF(url, underlying):
            "Could not save the searchable copy to \(url.lastPathComponent): \(underlying)"
        case let .outputValidationFailed(reason):
            "The generated PDF did not pass validation: \(reason)"
        }
    }
}

struct PDFOCRSearchableCopy: Sendable {
    let url: URL
    let pageCount: Int
}

private final class PDFOCRCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
