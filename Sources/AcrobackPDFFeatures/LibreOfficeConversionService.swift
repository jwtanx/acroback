import Foundation
import PDFKit

/// Runs LibreOffice's documented headless conversion filters when a system installation is present.
/// It does not bundle LibreOffice or depend on a Codex-specific runtime path.
public enum LibreOfficeConversionService {
    public enum OutputFormat: String, Sendable {
        case pdf
        case docx
        case xlsx
        case pptx
    }

    public struct Result: Sendable {
        public let outputURL: URL
        public let outputFormat: OutputFormat
        public let outputByteCount: Int
        /// Layout can change when fonts, Office-only features, or PDF import limitations are involved.
        public let notes: [String]
    }

    public enum Failure: LocalizedError {
        case libreOfficeNotFound
        case inputNotFound
        case invalidOutputExtension
        case sameSourceAndDestination
        case unsupportedConversion(source: String, target: String, detail: String)
        case couldNotLaunch(String)
        case conversionFailed(status: Int32, details: String)
        case outputMissing

        public var errorDescription: String? {
            switch self {
            case .libreOfficeNotFound:
                return "LibreOffice was not found. Install LibreOffice or make `soffice` available on PATH."
            case .inputNotFound:
                return "The source document could not be read."
            case .invalidOutputExtension:
                return "The output file extension does not match the selected format."
            case .sameSourceAndDestination:
                return "Save the converted copy to a different file so the source remains intact."
            case .unsupportedConversion(let source, let target, let detail):
                return "LibreOffice conversion from .\(source) to .\(target) is unavailable. \(detail)"
            case .couldNotLaunch(let detail):
                return "Could not start LibreOffice. \(detail)"
            case .conversionFailed(let status, let details):
                let message = details.trimmingCharacters(in: .whitespacesAndNewlines)
                return message.isEmpty
                    ? "LibreOffice conversion failed (exit code \(status))."
                    : "LibreOffice conversion failed: \(message)"
            case .outputMissing:
                return "LibreOffice did not create the converted file."
            }
        }
    }

    private static let officeInputExtensions: Set<String> = [
        "docx", "doc", "odt",
        "xlsx", "xls", "ods",
        "pptx", "ppt", "odp"
    ]

    /// Returns a runnable LibreOffice executable from standard macOS app locations or PATH.
    /// `environment` is injectable so callers and tests can supply the GUI process's PATH explicitly.
    public static func discoverExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> URL {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        var paths = [
            "/Applications/LibreOffice.app/Contents/MacOS/soffice",
            "/Applications/LibreOfficeDev.app/Contents/MacOS/soffice",
            home.appendingPathComponent("Applications/LibreOffice.app/Contents/MacOS/soffice").path,
            home.appendingPathComponent("Applications/LibreOfficeDev.app/Contents/MacOS/soffice").path,
            "/opt/homebrew/bin/soffice",
            "/usr/local/bin/soffice",
            "/opt/local/bin/soffice"
        ]

        if let searchPath = environment["PATH"] {
            for directory in searchPath.split(separator: ":", omittingEmptySubsequences: true) {
                paths.append(URL(fileURLWithPath: String(directory), isDirectory: true)
                    .appendingPathComponent("soffice").path)
                paths.append(URL(fileURLWithPath: String(directory), isDirectory: true)
                    .appendingPathComponent("libreoffice").path)
            }
        }

        var visited = Set<String>()
        for path in paths {
            let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
            guard visited.insert(standardizedPath).inserted,
                  fileManager.isExecutableFile(atPath: standardizedPath) else { continue }
            return URL(fileURLWithPath: standardizedPath)
        }
        throw Failure.libreOfficeNotFound
    }

    /// File extensions that can be converted to PDF by this service.
    public static var officeToPDFInputExtensions: Set<String> { officeInputExtensions }

    /// Converts a document and writes the result atomically to `outputURL`.
    ///
    /// Supported conversions are DOC/DOCX/ODT, XLS/XLSX/ODS, and PPT/PPTX/ODP to PDF; and PDF to
    /// DOCX through LibreOffice Writer's PDF import, XLSX as one row of extracted page text, and
    /// PPTX as one non-editable page image per slide.
    public static func convert(
        inputURL: URL,
        to format: OutputFormat,
        outputURL: URL,
        executableURL: URL? = nil
    ) throws -> Result {
        let hasInputScope = inputURL.startAccessingSecurityScopedResource()
        defer { if hasInputScope { inputURL.stopAccessingSecurityScopedResource() } }
        let hasOutputScope = outputURL.startAccessingSecurityScopedResource()
        defer { if hasOutputScope { outputURL.stopAccessingSecurityScopedResource() } }

        let inputPath = inputURL.standardizedFileURL.path
        guard FileManager.default.isReadableFile(atPath: inputPath) else { throw Failure.inputNotFound }
        let sourcePath = inputURL.standardizedFileURL.resolvingSymlinksInPath().path
        let destinationPath = outputURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard sourcePath != destinationPath else { throw Failure.sameSourceAndDestination }
        guard outputURL.pathExtension.lowercased() == format.rawValue else {
            throw Failure.invalidOutputExtension
        }

        let sourceExtension = inputURL.pathExtension.lowercased()
        switch (sourceExtension, format) {
        case (let ext, .pdf) where officeInputExtensions.contains(ext):
            break
        case ("pdf", .docx):
            break
        case ("pdf", .xlsx), ("pdf", .pptx):
            break
        default:
            throw Failure.unsupportedConversion(
                source: sourceExtension.isEmpty ? "unknown" : sourceExtension,
                target: format.rawValue,
                detail: "Supported sources are Office documents to PDF, plus PDF to DOCX, XLSX, or PPTX."
            )
        }

        if sourceExtension == "pdf", format == .pptx {
            let pdfData = try Data(contentsOf: inputURL, options: .mappedIfSafe)
            let images = try AcrobackPDFConversion.pagesAsImages(
                fromPDF: pdfData,
                format: .jpeg,
                options: .init(dpi: 144, jpegQuality: 0.9)
            )
            let deckData = try PDFImageSlideDeck.makePPTX(jpegPages: images)
            try deckData.write(to: outputURL, options: .atomic)
            return Result(
                outputURL: outputURL,
                outputFormat: format,
                outputByteCount: deckData.count,
                notes: ["Each PDF page is a full-slide image. The slide contents are not editable."]
            )
        }

        let executable = try executableURL ?? discoverExecutable()
        let fileManager = FileManager.default
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("acroback-libreoffice-\(UUID().uuidString)", isDirectory: true)
        let inputDirectory = workspace.appendingPathComponent("input", isDirectory: true)
        let outputDirectory = workspace.appendingPathComponent("output", isDirectory: true)
        let profileDirectory = workspace.appendingPathComponent("profile", isDirectory: true)
        try fileManager.createDirectory(at: inputDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workspace) }

        // Work on a private copy so that the user’s original document is never modified and the
        // generated filename is predictable even when source and destination folders differ.
        let inputCopy: URL
        if sourceExtension == "pdf", format == .xlsx {
            inputCopy = inputDirectory.appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent + ".csv")
            let csv = try csvPageText(from: inputURL)
            try Data(csv.utf8).write(to: inputCopy, options: .atomic)
        } else {
            inputCopy = inputDirectory.appendingPathComponent(inputURL.lastPathComponent)
            try fileManager.copyItem(at: inputURL, to: inputCopy)
        }
        let generatedURL = outputDirectory
            .appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(format.rawValue)

        let stdoutURL = workspace.appendingPathComponent("stdout.log")
        let stderrURL = workspace.appendingPathComponent("stderr.log")
        fileManager.createFile(atPath: stdoutURL.path, contents: nil)
        fileManager.createFile(atPath: stderrURL.path, contents: nil)
        let stdout = try FileHandle(forWritingTo: stdoutURL)
        let stderr = try FileHandle(forWritingTo: stderrURL)

        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "-env:UserInstallation=\(profileDirectory.absoluteString)",
            "--headless",
            "--nologo",
            "--nodefault",
            "--nolockcheck",
            "--norestore",
            "--convert-to", format.rawValue,
            "--outdir", outputDirectory.path,
            inputCopy.path
        ]
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            try? stdout.close()
            try? stderr.close()
            throw Failure.couldNotLaunch(error.localizedDescription)
        }
        try? stdout.close()
        try? stderr.close()

        let standardError = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
        let standardOutput = (try? String(contentsOf: stdoutURL, encoding: .utf8)) ?? ""
        let diagnostics = [standardError, standardOutput]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")

        guard process.terminationStatus == 0 else {
            throw Failure.conversionFailed(status: process.terminationStatus, details: diagnostics)
        }
        guard fileManager.isReadableFile(atPath: generatedURL.path),
              let attributes = try? fileManager.attributesOfItem(atPath: generatedURL.path),
              let byteCount = attributes[.size] as? Int,
              byteCount > 0 else {
            throw Failure.outputMissing
        }

        let outputData = try Data(contentsOf: generatedURL, options: .mappedIfSafe)
        try outputData.write(to: outputURL, options: .atomic)

        var notes = ["Conversion layout may change if fonts or Office-only features are unavailable."]
        if sourceExtension == "pdf" {
            switch format {
            case .docx:
                notes.append("PDF-to-DOCX uses LibreOffice PDF text import; layout may be approximate, and scanned pages need OCR before conversion to editable text.")
            case .xlsx:
                notes.append("The workbook contains one row per PDF page with its extracted text; tables and layout are not preserved as cells.")
            case .pdf, .pptx:
                break
            }
        }
        return Result(outputURL: outputURL, outputFormat: format, outputByteCount: byteCount, notes: notes)
    }

    private static func csvPageText(from pdfURL: URL) throws -> String {
        guard let document = PDFDocument(url: pdfURL), !document.isLocked, document.pageCount > 0 else {
            throw Failure.inputNotFound
        }
        func csvCell(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var rows = ["Page,Extracted text"]
        rows.reserveCapacity(document.pageCount + 1)
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { throw Failure.inputNotFound }
            let text = (page.string ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            rows.append("\(index + 1),\(csvCell(text))")
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }
}
