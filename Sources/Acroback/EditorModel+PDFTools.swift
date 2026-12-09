import AppKit
import AcrobackPDFFeatures
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
extension EditorModel {
    func exportSearchablePDF() {
        guard let document, let data = document.dataRepresentation() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " searchable.pdf"
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }
        if fileURL?.standardizedFileURL == outputURL.standardizedFileURL {
            status = "Save the searchable copy to a different file so the source remains intact."
            return
        }
        status = "Creating searchable PDF…"
        Task {
            do {
                try await AcrobackOCR.writeSearchableCopy(data: data, to: outputURL, protectingSourceAt: fileURL)
                status = "Created searchable copy · \(outputURL.lastPathComponent)"
            } catch {
                status = "OCR failed: \(error.localizedDescription)"
            }
        }
    }

    func exportOCRText() {
        guard let document, let data = document.dataRepresentation() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " OCR.txt"
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }
        status = "Recognizing text on every page…"
        Task {
            do {
                let text = try await AcrobackOCR.extractText(from: data)
                try Data(text.utf8).write(to: outputURL, options: .atomic)
                status = "Saved OCR text · \(outputURL.lastPathComponent)"
            } catch {
                status = "OCR text export failed: \(error.localizedDescription)"
            }
        }
    }

    func compareWithAnotherPDF() {
        guard let document else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.prompt = "Compare"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let revised = PDFDocument(url: url) else {
            status = "Could not open the comparison PDF."
            return
        }
        comparisonReport = PDFComparisonService.compare(original: document, revised: revised)
        activeSheet = .comparison
        let report = comparisonReport!
        status = report.hasChanges
            ? "Comparison found \(report.changedPages.count) changed, \(report.addedPages.count) added, and \(report.removedPages.count) removed page(s)"
            : "No text differences found"
    }

    func presentCompression() {
        guard document != nil else { return }
        activeSheet = .compression
    }

    func compressCurrentPDF(mode: AcrobackPDFConversion.CompressionMode) {
        guard let document, let input = document.dataRepresentation() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " compressed.pdf"
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }
        if fileURL?.standardizedFileURL == outputURL.standardizedFileURL {
            status = "Save the compressed copy to a different file so the source remains intact."
            return
        }
        do {
            let result = try AcrobackPDFConversion.compressPDF(input, mode: mode)
            try result.data.write(to: outputURL, options: .atomic)
            let amount = abs(result.bytesSaved)
            let unit = ByteCountFormatter.string(fromByteCount: Int64(amount), countStyle: .file)
            if result.bytesSaved >= 0 {
                status = "Compressed by \(unit) · \(outputURL.lastPathComponent)"
            } else {
                status = "Output is \(unit) larger · \(outputURL.lastPathComponent)"
            }
        } catch {
            status = "Compression failed: \(error.localizedDescription)"
        }
    }

    func protectCurrentPDF(userPassword: String, ownerPassword: String) {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " protected.pdf"
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }
        if fileURL?.standardizedFileURL == outputURL.standardizedFileURL {
            status = "Save the protected copy to a different file so the source remains intact."
            return
        }
        do {
            try PDFSecurityService.writePasswordProtectedCopy(
                of: document,
                to: outputURL,
                userPassword: userPassword,
                ownerPassword: ownerPassword
            )
            status = "Protected copy saved · \(outputURL.lastPathComponent)"
        } catch {
            status = "Could not protect PDF: \(error.localizedDescription)"
        }
    }

    func clearDocumentMetadata() {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " metadata cleared.pdf"
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }
        if fileURL?.standardizedFileURL == outputURL.standardizedFileURL {
            status = "Save the metadata-cleared copy to a different file so the source remains intact."
            return
        }
        do {
            try PDFSecurityService.writeMetadataClearedCopy(of: document, to: outputURL)
            status = "Cleared standard document metadata · \(outputURL.lastPathComponent)"
        } catch {
            status = "Could not clear metadata: \(error.localizedDescription)"
        }
    }

    func exportPDFAsText() {
        guard let document, let data = document.dataRepresentation() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + ".txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(AcrobackPDFConversion.extractText(fromPDF: data).utf8).write(to: url, options: .atomic)
            status = "Exported PDF text · \(url.lastPathComponent)"
        } catch { status = "Text export failed: \(error.localizedDescription)" }
    }

    func exportPDFAsRTF() {
        guard let document, let data = document.dataRepresentation() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.rtf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + ".rtf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AcrobackPDFConversion.pdfToRTF(data).write(to: url, options: .atomic)
            status = "Exported PDF text to RTF · \(url.lastPathComponent)"
        } catch { status = "RTF export failed: \(error.localizedDescription)" }
    }

    func convertImagesToPDF() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.image]
        openPanel.allowsMultipleSelection = true
        openPanel.prompt = "Convert to PDF"
        guard openPanel.runModal() == .OK, !openPanel.urls.isEmpty else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.pdf]
        savePanel.nameFieldStringValue = "Images.pdf"
        guard savePanel.runModal() == .OK, let outputURL = savePanel.url else { return }
        do {
            let imageData = try openPanel.urls.map { try Data(contentsOf: $0) }
            try AcrobackPDFConversion.imagesToPDF(imageData).write(to: outputURL, options: .atomic)
            status = "Converted \(imageData.count) image(s) to PDF · \(outputURL.lastPathComponent)"
        } catch { status = "Image conversion failed: \(error.localizedDescription)" }
    }

    func convertTextOrRTFToPDF() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.plainText, .rtf]
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "Convert to PDF"
        guard openPanel.runModal() == .OK, let inputURL = openPanel.url else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.pdf]
        savePanel.nameFieldStringValue = inputURL.deletingPathExtension().lastPathComponent + ".pdf"
        guard savePanel.runModal() == .OK, let outputURL = savePanel.url else { return }
        do {
            let input = try Data(contentsOf: inputURL)
            let output: Data
            if inputURL.pathExtension.lowercased() == "rtf" {
                output = try AcrobackPDFConversion.rtfToPDF(input)
            } else {
                output = try AcrobackPDFConversion.plainTextToPDF(String(decoding: input, as: UTF8.self))
            }
            try output.write(to: outputURL, options: .atomic)
            status = "Converted to PDF · \(outputURL.lastPathComponent)"
        } catch { status = "Document conversion failed: \(error.localizedDescription)" }
    }

    func presentOfficeConversion() {
        let panel = NSOpenPanel()
        let extensions = ["pdf", "docx", "doc", "odt", "xlsx", "xls", "ods", "pptx", "ppt", "odp"]
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Source"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        officeInputURL = url
        officeConversionResult = nil
        officeConversionError = nil
        activeSheet = .officeConversion
    }

    func runOfficeConversion(to format: LibreOfficeConversionService.OutputFormat) {
        guard let inputURL = officeInputURL else { return }
        let outputURL: URL
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .data]
        panel.nameFieldStringValue = inputURL.deletingPathExtension().lastPathComponent + "." + format.rawValue
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        outputURL = selectedURL
        if inputURL.standardizedFileURL == outputURL.standardizedFileURL {
            status = "Save the converted copy to a different file so the source remains intact."
            return
        }
        status = "Converting with LibreOffice…"
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try LibreOfficeConversionService.convert(inputURL: inputURL, to: format, outputURL: outputURL)
                }.value
                status = "Converted · \(result.outputURL.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: Int64(result.outputByteCount), countStyle: .file))"
                officeConversionResult = result
                officeConversionError = nil
            } catch {
                officeConversionError = error.localizedDescription
                status = "Office conversion failed: \(error.localizedDescription)"
            }
        }
    }
}
