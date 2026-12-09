import AppKit
import AcrobackPDFiumBridge
import AcrobackPDFFeatures
import AcrobackTextCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

enum EditorSheet: String, Identifiable {
    case exportImages
    case addText
    case editText
    case signature
    case comment
    case comparison
    case compression
    case security
    case officeConversion

    var id: String { rawValue }
}

enum ImageExportFormat: String, CaseIterable, Identifiable {
    case png = "PNG"
    case jpeg = "JPEG"
    case tiff = "TIFF"

    var id: String { rawValue }
    var fileExtension: String { rawValue.lowercased() == "jpeg" ? "jpg" : rawValue.lowercased() }

    var bitmapType: NSBitmapImageRep.FileType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        }
    }
}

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

private func renderSignature(_ strokes: [SignatureStroke]) -> CGImage? {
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

private func isFreeTextAnnotation(_ annotation: PDFAnnotation) -> Bool {
    let subtype = PDFAnnotationSubtype.freeText.rawValue
    let typeName = subtype.hasPrefix("/") ? String(subtype.dropFirst()) : subtype
    return annotation.type == typeName
}

private func isStickyNote(_ annotation: PDFAnnotation) -> Bool {
    let subtype = PDFAnnotationSubtype.text.rawValue
    let typeName = subtype.hasPrefix("/") ? String(subtype.dropFirst()) : subtype
    return annotation.type == typeName
}

private func readableText(for selection: PDFSelection, on page: PDFPage) -> String? {
    guard let pageText = page.string, !pageText.isEmpty else { return nil }

    let selectedLines = selection.selectionsByLine()
        .map { $0.bounds(for: page) }
        .filter { !$0.isNull && !$0.isEmpty }
        .sorted {
            if abs($0.midY - $1.midY) > 0.5 { return $0.midY > $1.midY }
            return $0.minX < $1.minX
        }
    guard !selectedLines.isEmpty else { return nil }

    let source = pageText as NSString
    var matchesByLine = Array(repeating: [NSRange](), count: selectedLines.count)
    var location = 0

    while location < source.length {
        let characterRange = source.rangeOfComposedCharacterSequence(at: location)
        let character = source.substring(with: characterRange)
        let nextLocation = characterRange.location + characterRange.length
        location = nextLocation

        guard !character.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let characterSelection = page.selection(for: characterRange) else { continue }
        let characterBounds = characterSelection.bounds(for: page)
        guard !characterBounds.isNull, !characterBounds.isEmpty else { continue }

        var bestLineIndex: Int?
        var bestOverlap = 0.0
        for (lineIndex, lineBounds) in selectedLines.enumerated() {
            let overlap = characterBounds.intersection(lineBounds)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let horizontalCoverage = overlap.width / characterBounds.width
            let verticalCoverage = overlap.height / characterBounds.height
            guard horizontalCoverage >= 0.35, verticalCoverage >= 0.35 else { continue }
            let score = horizontalCoverage * verticalCoverage
            if score > bestOverlap {
                bestOverlap = score
                bestLineIndex = lineIndex
            }
        }
        if let bestLineIndex {
            matchesByLine[bestLineIndex].append(characterRange)
        }
    }

    let recoveredLines = matchesByLine.compactMap { ranges -> String? in
        guard let first = ranges.map(\.location).min(),
              let end = ranges.map({ $0.location + $0.length }).max(),
              end > first else { return nil }
        let value = source.substring(with: NSRange(location: first, length: end - first))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    guard !recoveredLines.isEmpty else { return nil }
    return recoveredLines.joined(separator: "\n")
}

private struct RecognizedPDFText {
    let string: String
    let bounds: CGRect
}

private func recognizedTextRanges(in text: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var wordStart: String.Index?

    for index in text.indices {
        if text[index].isWhitespace {
            if let start = wordStart {
                ranges.append(start..<index)
                wordStart = nil
            }
        } else if wordStart == nil {
            wordStart = index
        }
    }
    if let wordStart {
        ranges.append(wordStart..<text.endIndex)
    }
    return ranges
}

private func renderedPageImage(_ page: PDFPage) -> CGImage? {
    let pageBounds = page.bounds(for: .mediaBox)
    guard !pageBounds.isEmpty else { return nil }
    let requestedSize = CGSize(width: ceil(pageBounds.width * 3), height: ceil(pageBounds.height * 3))
    let thumbnail = page.thumbnail(of: requestedSize, for: .mediaBox)
    var proposedBounds = CGRect(origin: .zero, size: requestedSize)
    guard let pageImage = thumbnail.cgImage(forProposedRect: &proposedBounds, context: nil, hints: nil),
          pageImage.width > 0, pageImage.height > 0 else { return nil }
    return pageImage
}

private func recognizedText(in page: PDFPage, bounds: CGRect) -> RecognizedPDFText? {
    let pageBounds = page.bounds(for: .mediaBox)
    guard let pageImage = renderedPageImage(page) else { return nil }

    // Leave enough room to recognize a whole word when the drag lands close
    // to the glyph edges, then filter OCR results back to the user's selection.
    let recognitionMargin = max(6, min(18, bounds.height * 0.65))
    let cropBounds = bounds.insetBy(dx: -recognitionMargin, dy: -recognitionMargin).intersection(pageBounds)
    guard !cropBounds.isNull, !cropBounds.isEmpty else { return nil }
    let scaleX = CGFloat(pageImage.width) / pageBounds.width
    let scaleY = CGFloat(pageImage.height) / pageBounds.height
    let imageBounds = CGRect(x: 0, y: 0, width: CGFloat(pageImage.width), height: CGFloat(pageImage.height))
    let cropRect = CGRect(
        x: (cropBounds.minX - pageBounds.minX) * scaleX,
        y: (pageBounds.maxY - cropBounds.maxY) * scaleY,
        width: cropBounds.width * scaleX,
        height: cropBounds.height * scaleY
    ).integral.intersection(imageBounds)
    guard !cropRect.isNull, !cropRect.isEmpty, let crop = pageImage.cropping(to: cropRect) else { return nil }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(cgImage: crop).perform([request])
    } catch {
        return nil
    }

    let observations = (request.results ?? []).sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02 {
                return $0.boundingBox.midY > $1.boundingBox.midY
            }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }

    func mappedPageBounds(for normalizedBounds: CGRect) -> CGRect {
        let imageMinX = cropRect.minX + normalizedBounds.minX * cropRect.width
        let imageMaxX = cropRect.minX + normalizedBounds.maxX * cropRect.width
        let imageTopY = cropRect.minY + (1 - normalizedBounds.maxY) * cropRect.height
        let imageBottomY = cropRect.minY + (1 - normalizedBounds.minY) * cropRect.height
        return CGRect(
            x: pageBounds.minX + imageMinX / scaleX,
            y: pageBounds.maxY - imageBottomY / scaleY,
            width: (imageMaxX - imageMinX) / scaleX,
            height: (imageBottomY - imageTopY) / scaleY
        )
    }

    var selectedLines: [String] = []
    var selectedBounds = CGRect.null
    for observation in observations {
        guard let candidate = observation.topCandidates(1).first else { continue }
        var selectedWords: [String] = []
        for range in recognizedTextRanges(in: candidate.string) {
            guard let rangeBox = try? candidate.boundingBox(for: range) else { continue }
            let wordBounds = mappedPageBounds(for: rangeBox.boundingBox)
            let overlap = wordBounds.intersection(bounds)
            guard !overlap.isNull, !overlap.isEmpty,
                  overlap.width / max(1, wordBounds.width) >= 0.25,
                  overlap.height / max(1, wordBounds.height) >= 0.15 else { continue }
            selectedWords.append(String(candidate.string[range]))
            selectedBounds = selectedBounds.isNull ? wordBounds : selectedBounds.union(wordBounds)
        }
        if !selectedWords.isEmpty {
            selectedLines.append(selectedWords.joined(separator: " "))
        }
    }

    guard !selectedLines.isEmpty, !selectedBounds.isNull else { return nil }
    return RecognizedPDFText(string: selectedLines.joined(separator: "\n"), bounds: selectedBounds)
}

private func uniformBackgroundColor(on page: PDFPage, around textBounds: CGRect) -> NSColor? {
    let pageBounds = page.bounds(for: .mediaBox)
    guard let pageImage = renderedPageImage(page) else { return nil }
    let bitmap = NSBitmapImageRep(cgImage: pageImage)
    let scaleX = CGFloat(pageImage.width) / pageBounds.width
    let scaleY = CGFloat(pageImage.height) / pageBounds.height
    let gap: CGFloat = 6
    let points = [
        CGPoint(x: textBounds.minX - gap, y: textBounds.midY),
        CGPoint(x: textBounds.maxX + gap, y: textBounds.midY),
        CGPoint(x: textBounds.midX, y: textBounds.minY - gap),
        CGPoint(x: textBounds.midX, y: textBounds.maxY + gap),
        CGPoint(x: textBounds.minX - gap, y: textBounds.minY - gap),
        CGPoint(x: textBounds.maxX + gap, y: textBounds.minY - gap),
        CGPoint(x: textBounds.minX - gap, y: textBounds.maxY + gap),
        CGPoint(x: textBounds.maxX + gap, y: textBounds.maxY + gap)
    ].filter { pageBounds.insetBy(dx: -1, dy: -1).contains($0) }

    let samples = points.compactMap { point -> NSColor? in
        let x = Int((point.x - pageBounds.minX) * scaleX)
        let y = Int((pageBounds.maxY - point.y) * scaleY)
        return bitmap.colorAt(x: min(bitmap.pixelsWide - 1, max(0, x)),
                              y: min(bitmap.pixelsHigh - 1, max(0, y)))?.usingColorSpace(.deviceRGB)
    }
    guard samples.count >= 3 else { return nil }
    let red = samples.map(\.redComponent).reduce(0, +) / CGFloat(samples.count)
    let green = samples.map(\.greenComponent).reduce(0, +) / CGFloat(samples.count)
    let blue = samples.map(\.blueComponent).reduce(0, +) / CGFloat(samples.count)
    let alpha = samples.map(\.alphaComponent).reduce(0, +) / CGFloat(samples.count)
    let color = NSColor(deviceRed: red, green: green, blue: blue, alpha: alpha)
    let isUniform = samples.allSatisfy { sample in
        max(abs(sample.redComponent - red), abs(sample.greenComponent - green), abs(sample.blueComponent - blue)) < 0.12
    }
    return isUniform ? color : nil
}

@main
struct AcrobackApp: App {
    @StateObject private var model = EditorModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PDF…") { model.openPDF() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Save") { model.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(model.document == nil)
                Button("Save As…") { model.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.document == nil)
                Button("Add Signature…") { model.presentSignatureSheet() }
                    .disabled(model.document == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.canUndo)
            }
        }
    }
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var document: PDFDocument?
    @Published var fileURL: URL?
    @Published var selectedPage = 0
    @Published var revision = 0
    @Published var status = "Open a PDF to begin"
    @Published var selectedAnnotation: PDFAnnotation?
    @Published var history: [HistoryItem] = []
    @Published var activeSheet: EditorSheet?
    @Published var textDraft = ""
    @Published var textFontFamily = "System"
    @Published var textFontSize = 16.0
    @Published var textIsBold = false
    @Published var textIsItalic = false
    @Published var textColor = Color.black
    @Published var commentDraft = ""
    @Published var comparisonReport: PDFComparisonReport?
    @Published var officeInputURL: URL?
    @Published var officeConversionResult: LibreOfficeConversionService.Result?
    @Published var officeConversionError: String?
    @Published private(set) var savedSignatures: [SavedSignature] = []

    let fontFamilies = ["System", "Helvetica Neue", "Avenir Next", "Georgia", "Times New Roman", "Courier New"]

    private struct Snapshot {
        let data: Data
        let description: String
        let selectedPage: Int
    }
    private var snapshots: [Snapshot] = []
    private var sourcePDFData: Data?
    private var hasAppChangesSinceSource = false
    private var annotationBeingEdited: PDFAnnotation?
    private var commentBeingEdited: PDFAnnotation?
    private var selectedAnnotationPageIndex: Int?
    private var embeddedTextBeingEdited: String?
    private var embeddedTextSelectionBounds: CGRect?
    private var embeddedTextOverlayBounds: CGRect?
    private var embeddedTextNeedsOverlayReplacement = false
    private var embeddedTextPageIndex: Int?
    weak var pdfView: InteractivePDFView?

    init() {
        loadSavedSignatures()
    }

    private var signatureLibraryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Acroback", isDirectory: true)
            .appendingPathComponent("signatures.json")
    }

    private func loadSavedSignatures() {
        guard let url = signatureLibraryURL,
              let data = try? Data(contentsOf: url),
              let signatures = try? JSONDecoder().decode([SavedSignature].self, from: data) else { return }
        savedSignatures = signatures
    }

    @discardableResult
    func saveSignature(name: String, strokes: [SignatureStroke]) -> SavedSignature? {
        let signatureName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !signatureName.isEmpty, strokes.contains(where: { !$0.points.isEmpty }),
              let url = signatureLibraryURL else {
            status = "Draw a signature and give it a name before saving."
            return nil
        }

        let signature = SavedSignature(name: signatureName, strokes: strokes)
        var updated = savedSignatures
        updated.append(signature)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try JSONEncoder().encode(updated)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            savedSignatures = updated
            status = "Saved signature for reuse on this Mac"
            return signature
        } catch {
            status = "Could not save signature: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func removeSavedSignature(id: UUID) -> Bool {
        guard let url = signatureLibraryURL else {
            status = "Could not remove the saved signature."
            return false
        }

        let updated = savedSignatures.filter { $0.id != id }
        guard updated.count != savedSignatures.count else { return false }

        do {
            if updated.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } else {
                let data = try JSONEncoder().encode(updated)
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            savedSignatures = updated
            status = "Removed saved signature"
            return true
        } catch {
            status = "Could not remove saved signature: \(error.localizedDescription)"
            return false
        }
    }

    func presentSignatureSheet() {
        guard document?.page(at: selectedPage) != nil else { return }
        activeSheet = .signature
    }

    @discardableResult
    func placeSignature(strokes: [SignatureStroke], name: String) -> Bool {
        guard let document, let page = document.page(at: selectedPage),
              let image = renderSignature(strokes) else {
            status = "Choose a saved signature or draw one first."
            return false
        }
        let pageBounds = page.bounds(for: .mediaBox)
        let imageSize = CGSize(width: image.width, height: image.height)
        let factor = min(pageBounds.width * 0.32 / imageSize.width, pageBounds.height * 0.12 / imageSize.height)
        let size = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
        let bounds = CGRect(
            x: pageBounds.midX - size.width / 2,
            y: pageBounds.minY + pageBounds.height * 0.14,
            width: size.width,
            height: size.height
        )
        checkpoint("Added signature")
        let annotation = ImagePDFAnnotation(bounds: bounds, image: image)
        annotation.contents = "Signature · \(name)"
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = selectedPage
        activeSheet = nil
        revision += 1
        status = "Placed signature · drag it to position and resize"
        return true
    }

    var pageCount: Int { document?.pageCount ?? 0 }
    var canUndo: Bool { !snapshots.isEmpty }
    var isEditingEmbeddedText: Bool { embeddedTextBeingEdited != nil || embeddedTextSelectionBounds != nil }
    var isEditingComment: Bool { commentBeingEdited != nil }
    var needsManualEmbeddedTextEntry: Bool { embeddedTextNeedsOverlayReplacement && textDraft.isEmpty }

    func openPDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Open PDF"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    private func resetTransientEditorState() {
        selectedAnnotation = nil
        selectedAnnotationPageIndex = nil
        annotationBeingEdited = nil
        embeddedTextBeingEdited = nil
        embeddedTextSelectionBounds = nil
        embeddedTextOverlayBounds = nil
        embeddedTextNeedsOverlayReplacement = false
        embeddedTextPageIndex = nil
        textDraft = ""
        commentDraft = ""
        commentBeingEdited = nil
        activeSheet = nil
        pdfView?.clearSelection()
    }

    func load(_ url: URL) {
        guard let pdf = PDFDocument(url: url) else {
            status = "Could not open that PDF."
            return
        }
        resetTransientEditorState()
        document = pdf
        fileURL = url
        sourcePDFData = try? Data(contentsOf: url)
        hasAppChangesSinceSource = false
        selectedPage = 0
        snapshots.removeAll()
        history.removeAll()
        revision += 1
        status = "\(pdf.pageCount) pages · \(url.lastPathComponent)"
    }

    func save() {
        guard let document else { return }
        let target: URL
        if let fileURL {
            target = fileURL
        } else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "Untitled.pdf"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            target = url
        }
        guard let data = document.dataRepresentation() else {
            status = "Could not encode the PDF."
            return
        }
        do {
            try data.write(to: target, options: .atomic)
            fileURL = target
            sourcePDFData = data
            hasAppChangesSinceSource = false
            status = "Saved \(target.lastPathComponent)"
        } catch {
            status = "Save failed: \(error.localizedDescription)"
        }
    }

    func saveAs() {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " copy.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = document.dataRepresentation() else {
            status = "Could not encode the PDF."
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            fileURL = url
            sourcePDFData = data
            hasAppChangesSinceSource = false
            status = "Saved copy as \(url.lastPathComponent)"
        } catch { status = "Save As failed: \(error.localizedDescription)" }
    }

    func checkpoint(_ description: String) {
        guard let data = document?.dataRepresentation() else { return }
        hasAppChangesSinceSource = true
        snapshots.append(Snapshot(data: data, description: description, selectedPage: selectedPage))
        history.insert(HistoryItem(title: description, time: Date()), at: 0)
        if snapshots.count > 25 { snapshots.removeFirst() }
        if history.count > 25 { history.removeLast() }
    }

    func undo() {
        guard let last = snapshots.last, let restored = PDFDocument(data: last.data) else { return }
        snapshots.removeLast()
        resetTransientEditorState()
        document = restored
        selectedPage = min(last.selectedPage, max(0, restored.pageCount - 1))
        revision += 1
        if !history.isEmpty { history.removeFirst() }
        hasAppChangesSinceSource = true
        status = "Restored before: \(last.description)"
    }

    func selectPage(_ index: Int) {
        guard let document, index >= 0, index < document.pageCount, let page = document.page(at: index) else { return }
        if selectedAnnotationPageIndex != index {
            selectedAnnotation = nil
            selectedAnnotationPageIndex = nil
        }
        selectedPage = index
        pdfView?.go(to: page)
    }

    func appendPDF() {
        guard let document else { openPDF(); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Pages"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        checkpoint("Added pages from \(urls.count) PDF file(s)")
        for url in urls {
            guard let other = PDFDocument(url: url) else { continue }
            for index in 0..<other.pageCount {
                if let page = other.page(at: index) { document.insert(page, at: document.pageCount) }
            }
        }
        revision += 1
        status = "Added pages · \(document.pageCount) pages total"
    }

    func deleteSelectedPage() {
        guard let document, document.pageCount > 1, selectedPage < document.pageCount else { return }
        let removedIndex = selectedPage
        checkpoint("Removed page \(selectedPage + 1)")
        document.removePage(at: removedIndex)
        if selectedAnnotationPageIndex == removedIndex {
            selectedAnnotation = nil
            selectedAnnotationPageIndex = nil
        } else if let annotationPageIndex = selectedAnnotationPageIndex,
                  annotationPageIndex > removedIndex {
            selectedAnnotationPageIndex = annotationPageIndex - 1
        }
        selectedPage = min(selectedPage, document.pageCount - 1)
        if let page = document.page(at: selectedPage) { pdfView?.go(to: page) }
        revision += 1
        status = "Removed a page · \(document.pageCount) pages left"
    }

    func moveSelectedPage(_ delta: Int) {
        guard let document, let page = document.page(at: selectedPage) else { return }
        let newIndex = selectedPage + delta
        guard newIndex >= 0, newIndex < document.pageCount else { return }
        checkpoint("Moved page \(selectedPage + 1) to position \(newIndex + 1)")
        if selectedAnnotationPageIndex == selectedPage {
            selectedAnnotationPageIndex = newIndex
        }
        document.removePage(at: selectedPage)
        document.insert(page, at: newIndex)
        selectedPage = newIndex
        revision += 1
        selectPage(newIndex)
        status = "Reordered pages"
    }

    func rotateSelectedPage() {
        guard let document, let page = document.page(at: selectedPage) else { return }
        checkpoint("Rotated page \(selectedPage + 1)")
        page.rotation = (page.rotation + 90) % 360
        revision += 1
        status = "Rotated page \(selectedPage + 1)"
    }

    func addText() {
        guard document?.page(at: selectedPage) != nil else { return }
        textDraft = ""
        textFontFamily = "System"
        textFontSize = 16
        textIsBold = false
        textIsItalic = false
        textColor = .black
        annotationBeingEdited = nil
        embeddedTextBeingEdited = nil
        embeddedTextSelectionBounds = nil
        embeddedTextOverlayBounds = nil
        embeddedTextNeedsOverlayReplacement = false
        activeSheet = .addText
    }

    func placeTextAnnotation() {
        guard let document, let page = document.page(at: selectedPage) else { return }
        let text = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        checkpoint("Added text annotation")
        let bounds = page.bounds(for: .mediaBox)
        let font = makeDraftFont()
        let fontSize = font.pointSize
        let width = min(max(72, (text as NSString).size(withAttributes: [.font: font]).width + 12), max(72, bounds.width - 24))
        let height = max(28, fontSize * 1.6)
        let x = min(max(bounds.minX + 12, bounds.midX - width / 2), bounds.maxX - width - 12)
        let y = min(max(bounds.minY + 12, bounds.midY - height / 2), bounds.maxY - height - 12)
        let box = CGRect(x: x, y: y, width: width, height: height)
        let annotation = PDFAnnotation(bounds: box, forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = font
        annotation.fontColor = NSColor(textColor)
        annotation.color = .clear
        // Keep PDFKit from opening its inline FreeText editor over the canvas.
        // Acroback edits text through the Edit Text sheet and handles movement itself.
        annotation.isReadOnly = true
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = selectedPage
        revision += 1
        activeSheet = nil
        status = "Added text · double-click to edit, drag a handle to resize"
    }

    func addMarkup(_ kind: PDFCommentMarkupKind) {
        guard let selection = pdfView?.currentSelection,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            status = "Select PDF text before adding a markup."
            return
        }
        let items = PDFCommentMarkupService.makeMarkups(for: selection, kind: kind)
        guard !items.isEmpty else {
            status = "Could not place a markup over the selected text."
            return
        }
        checkpoint("Added \(kind.title.lowercased()) markup")
        for item in items { item.page.addAnnotation(item.annotation) }
        if let last = items.last, let pageIndex = document?.index(for: last.page), pageIndex != NSNotFound {
            selectedAnnotation = last.annotation
            selectedAnnotationPageIndex = pageIndex
        }
        revision += 1
        pdfView?.needsDisplay = true
        status = "Added \(kind.title.lowercased()) to \(items.count) selected text line(s)"
    }

    func addComment() {
        guard document?.page(at: selectedPage) != nil else { return }
        commentDraft = ""
        commentBeingEdited = nil
        activeSheet = .comment
    }

    func editSelectedComment() {
        guard let annotation = selectedAnnotation, isStickyNote(annotation) else { return }
        commentBeingEdited = annotation
        commentDraft = annotation.contents ?? ""
        activeSheet = .comment
    }

    func saveComment() {
        let contents = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contents.isEmpty else {
            status = "A comment cannot be empty."
            return
        }
        if let annotation = commentBeingEdited {
            guard annotation.page != nil else {
                status = "The selected comment is no longer on this page."
                return
            }
            checkpoint("Edited comment")
            annotation.contents = contents
            selectedAnnotation = annotation
            commentBeingEdited = nil
            activeSheet = nil
            revision += 1
            status = "Updated comment"
            return
        }
        guard let page = document?.page(at: selectedPage) else { return }
        let pageBounds = page.bounds(for: .cropBox)
        guard let annotation = PDFCommentMarkupService.makeStickyNote(
            contents: contents,
            on: page,
            at: CGPoint(x: pageBounds.midX, y: pageBounds.midY)
        ) else {
            status = "Could not place the comment on this page."
            return
        }
        checkpoint("Added comment")
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = selectedPage
        commentBeingEdited = nil
        activeSheet = nil
        revision += 1
        status = "Added comment · double-click to edit"
    }

    func editSelectedText() {
        guard let annotation = selectedAnnotation else {
            guard let selection = pdfView?.currentSelection,
                  let page = selection.pages.first,
                  let document else {
                status = "Select text in the PDF or click an Acroback text annotation first."
                return
            }
            let selectedText = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let selectionBounds = pdfView?.textSelectionBounds(on: page)
            let recognizedSelection = selectionBounds.flatMap { recognizedText(in: page, bounds: $0) }
            let hasSelectionBounds = selectionBounds != nil
            let textMapMatchesVisualText = hasSelectionBounds
                ? extractedTextMatchesOCR(selectedText, recognizedSelection?.string)
                : true
            let needsVisualReplacement = !isReadablePDFText(selectedText) || !textMapMatchesVisualText
            guard !selectedText.isEmpty || selectionBounds != nil else {
                status = "Select text in the PDF or click an Acroback text annotation first."
                return
            }
            guard !needsVisualReplacement || selectionBounds != nil else {
                status = "Drag across this PDF text to select it before choosing Edit Text."
                return
            }
            let pageIndex = document.index(for: page)
            guard pageIndex != NSNotFound else {
                status = "Could not locate the selected text's page."
                return
            }
            embeddedTextBeingEdited = needsVisualReplacement ? nil : selectedText
            embeddedTextSelectionBounds = selectionBounds
            embeddedTextNeedsOverlayReplacement = needsVisualReplacement
            embeddedTextPageIndex = pageIndex
            annotationBeingEdited = nil
            embeddedTextOverlayBounds = needsVisualReplacement
                ? (recognizedSelection?.bounds ?? selectionBounds)
                : nil
            let readableSelection = readableText(for: selection, on: page)
            let extractedText = needsVisualReplacement
                ? recognizedSelection?.string
                : readableSelection
            if let extractedText, isReadablePDFText(extractedText) {
                textDraft = extractedText
            } else {
                textDraft = needsVisualReplacement ? "" : selectedText
            }
            if let attributed = selection.attributedString, attributed.length > 0,
               let font = attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                loadDraftStyle(font: font, color: attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
            }
            activeSheet = .editText
            return
        }
        guard isFreeTextAnnotation(annotation) else {
            status = "Select a text annotation added in Acroback to edit its text."
            return
        }
        annotationBeingEdited = annotation
        embeddedTextBeingEdited = nil
        embeddedTextSelectionBounds = nil
        embeddedTextOverlayBounds = nil
        embeddedTextNeedsOverlayReplacement = false
        embeddedTextPageIndex = nil
        textDraft = annotation.contents ?? ""
        loadDraftStyle(font: annotation.font, color: annotation.fontColor)
        activeSheet = .editText
    }

    @discardableResult
    func saveTextEdit() -> Bool {
        let text = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            status = "Text cannot be empty."
            return false
        }
        if embeddedTextNeedsOverlayReplacement {
            guard let bounds = embeddedTextOverlayBounds,
                  let document,
                  let pageIndex = embeddedTextPageIndex,
                  let page = document.page(at: pageIndex) else {
                status = "Could not locate the selected PDF text. Drag across it and try again."
                return false
            }
            guard let background = uniformBackgroundColor(on: page, around: bounds) else {
                status = "Acroback can’t safely cover this text because its background isn’t uniform."
                return false
            }
            return addVisualTextReplacement(text, on: page, pageIndex: pageIndex, bounds: bounds, background: background)
        }
        if let originalEmbeddedText = embeddedTextBeingEdited {
            return replaceEmbeddedText(originalEmbeddedText, with: text)
        }
        guard let annotation = annotationBeingEdited,
              let document,
              let pageIndex = selectedAnnotationPageIndex,
              let page = document.page(at: pageIndex) else { return false }
        checkpoint("Edited text annotation")
        let font = makeDraftFont()
        let pageBounds = page.bounds(for: .mediaBox)
        let width = min(max(72, (text as NSString).size(withAttributes: [.font: font]).width + 12), max(72, pageBounds.width - 24))
        var newBounds = annotation.bounds
        newBounds.size = CGSize(width: width, height: max(newBounds.height, font.pointSize * 1.6))
        newBounds.origin.x = min(newBounds.minX, pageBounds.maxX - width - 12)
        let updated = PDFAnnotation(bounds: newBounds, forType: .freeText, withProperties: nil)
        updated.contents = text
        updated.font = font
        updated.fontColor = NSColor(textColor)
        updated.color = .clear
        updated.isReadOnly = true
        let border = PDFBorder()
        border.lineWidth = 0
        updated.border = border
        page.removeAnnotation(annotation)
        page.addAnnotation(updated)
        selectedAnnotation = updated
        annotationBeingEdited = nil
        activeSheet = nil
        revision += 1
        pdfView?.needsDisplay = true
        status = "Updated text annotation"
        return true
    }

    private func addVisualTextReplacement(_ text: String,
                                          on page: PDFPage,
                                          pageIndex: Int,
                                          bounds: CGRect,
                                          background: NSColor) -> Bool {
        checkpoint("Edited embedded PDF text")
        let font = makeDraftFont()
        var annotationBounds = bounds.insetBy(dx: -2, dy: -2)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width + 4
        let pageBounds = page.bounds(for: .mediaBox)
        annotationBounds.size.width = min(max(annotationBounds.width, textWidth), pageBounds.maxX - annotationBounds.minX - 2)
        annotationBounds.size.height = max(annotationBounds.height, font.pointSize * 1.35)

        let annotation = PDFAnnotation(bounds: annotationBounds, forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = font
        annotation.fontColor = NSColor(textColor)
        annotation.color = background
        annotation.isReadOnly = true
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = pageIndex
        annotationBeingEdited = nil
        embeddedTextBeingEdited = nil
        embeddedTextSelectionBounds = nil
        embeddedTextOverlayBounds = nil
        embeddedTextNeedsOverlayReplacement = false
        embeddedTextPageIndex = nil
        activeSheet = nil
        revision += 1
        pdfView?.clearSelection()
        status = "Replaced selected PDF text; this PDF uses an unreadable text map"
        return true
    }

    private func replaceEmbeddedText(_ original: String, with replacement: String) -> Bool {
        if original == replacement {
            embeddedTextBeingEdited = nil
            embeddedTextSelectionBounds = nil
            embeddedTextOverlayBounds = nil
            embeddedTextNeedsOverlayReplacement = false
            embeddedTextPageIndex = nil
            activeSheet = nil
            status = "Text was unchanged"
            return true
        }
        guard let document,
              let pageIndex = embeddedTextPageIndex,
              let inputData = hasAppChangesSinceSource
                ? document.dataRepresentation()
                : (sourcePDFData ?? document.dataRepresentation()) else {
            status = "Could not prepare the PDF for editing."
            return false
        }

        let selectedUTF16 = Array(original.utf16) + [0]
        let replacementUTF16 = Array(replacement.utf16) + [0]
        var outputBytes: UnsafeMutablePointer<UInt8>?
        var outputLength = 0
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let succeeded = inputData.withUnsafeBytes { inputBuffer in
            selectedUTF16.withUnsafeBufferPointer { selectedBuffer in
                replacementUTF16.withUnsafeBufferPointer { replacementBuffer in
                    errorBuffer.withUnsafeMutableBufferPointer { error in
                        AcrobackPDFReplaceEmbeddedText(
                            inputBuffer.bindMemory(to: UInt8.self).baseAddress,
                            inputData.count,
                            Int32(pageIndex),
                            selectedBuffer.baseAddress,
                            replacementBuffer.baseAddress,
                            &outputBytes,
                            &outputLength,
                            error.baseAddress,
                            error.count
                        )
                    }
                }
            }
        }

        guard succeeded == 1, let outputBytes, outputLength > 0 else {
            if let outputBytes { AcrobackPDFFreeBytes(outputBytes) }
            let message = errorBuffer.withUnsafeBufferPointer { buffer in
                let value = buffer.baseAddress.map(String.init(cString:)) ?? ""
                return value.isEmpty ? "PDFium could not replace the selected text." : value
            }
            status = message
            return false
        }
        let outputData = Data(bytes: outputBytes, count: outputLength)
        guard let editedDocument = PDFDocument(data: outputData),
              editedDocument.page(at: pageIndex) != nil else {
            AcrobackPDFFreeBytes(outputBytes)
            status = "The edited PDF could not be reopened."
            return false
        }
        AcrobackPDFFreeBytes(outputBytes)

        checkpoint("Edited embedded PDF text")
        self.document = editedDocument
        sourcePDFData = outputData
        hasAppChangesSinceSource = false
        selectedAnnotation = nil
        selectedAnnotationPageIndex = nil
        embeddedTextBeingEdited = nil
        embeddedTextSelectionBounds = nil
        embeddedTextOverlayBounds = nil
        embeddedTextNeedsOverlayReplacement = false
        embeddedTextPageIndex = nil
        activeSheet = nil
        revision += 1
        pdfView?.clearSelection()
        status = "Updated embedded PDF text · save to write changes"
        return true
    }

    private func makeDraftFont() -> NSFont {
        let size = CGFloat(min(96, max(6, textFontSize)))
        let base = textFontFamily == "System"
            ? NSFont.systemFont(ofSize: size)
            : (NSFont(name: textFontFamily, size: size) ?? NSFont.systemFont(ofSize: size))
        var traits: NSFontTraitMask = []
        if textIsBold { traits.insert(.boldFontMask) }
        if textIsItalic { traits.insert(.italicFontMask) }
        return traits.isEmpty ? base : NSFontManager.shared.convert(base, toHaveTrait: traits)
    }

    private func loadDraftStyle(font: NSFont?, color: NSColor?) {
        guard let font else { return }
        let family = font.familyName ?? "System"
        textFontFamily = fontFamilies.contains(family) ? family : "System"
        textFontSize = Double(font.pointSize)
        let traits = NSFontManager.shared.traits(of: font)
        textIsBold = traits.contains(.boldFontMask)
        textIsItalic = traits.contains(.italicFontMask)
        if let color { textColor = Color(nsColor: color) }
    }

    func selectAnnotation(_ annotation: PDFAnnotation?, on page: PDFPage?) {
        selectedAnnotation = annotation
        guard let annotation else {
            selectedAnnotationPageIndex = nil
            return
        }
        if let page, let document {
            let index = document.index(for: page)
            selectedAnnotationPageIndex = index == NSNotFound ? nil : index
        }
        status = isFreeTextAnnotation(annotation)
            ? "Selected text · double-click or choose Edit Text; drag handles to resize"
            : "Selected image annotation"
    }

    func annotationDragBegan() {
        checkpoint("Adjusted annotation")
    }

    func annotationDragEnded(_ annotation: PDFAnnotation, on page: PDFPage, resized: Bool) {
        selectedAnnotation = annotation
        if let document {
            let index = document.index(for: page)
            selectedAnnotationPageIndex = index == NSNotFound ? nil : index
        }
        revision += 1
        status = resized ? "Resized selected annotation" : "Moved selected annotation"
    }

    func addImage() {
        guard let document, let page = document.page(at: selectedPage) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Place Image"
        guard panel.runModal() == .OK, let url = panel.url,
              let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            status = "Could not open that image."
            return
        }
        let pageBounds = page.bounds(for: .mediaBox)
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let factor = min(0.45 * pageBounds.width / imageSize.width, 0.45 * pageBounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
        let bounds = CGRect(x: pageBounds.midX - size.width / 2, y: pageBounds.midY - size.height / 2, width: size.width, height: size.height)
        checkpoint("Added image annotation")
        let annotation = ImagePDFAnnotation(bounds: bounds, image: cgImage)
        annotation.contents = url.lastPathComponent
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = selectedPage
        revision += 1
        status = "Placed image annotation · drag it to position and resize"
    }

    func deleteSelectedAnnotation() {
        guard let annotation = selectedAnnotation,
              let pageIndex = selectedAnnotationPageIndex,
              let page = document?.page(at: pageIndex) else { return }
        checkpoint("Removed annotation")
        page.removeAnnotation(annotation)
        selectedAnnotation = nil
        selectedAnnotationPageIndex = nil
        revision += 1
        status = "Removed annotation"
    }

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

struct ExportImagesSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var format: ImageExportFormat = .png
    @State private var dpiText = "144"
    @State private var jpegQuality = 0.9
    @State private var selectedPageOnly = false
    @State private var showingFolderPicker = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 24))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Export Pages as Images").font(.title3.bold())
                    Text("Choose a format, resolution, and destination.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Form {
                Picker("Format", selection: $format) {
                    ForEach(ImageExportFormat.allCases) { value in
                        Text(value.rawValue).tag(value)
                    }
                }

                HStack {
                    Text("Resolution")
                    Spacer()
                    TextField("144", text: $dpiText)
                        .frame(width: 78)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                    Text("DPI").foregroundStyle(.secondary)
                }

                if format == .jpeg {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("JPEG Quality")
                            Spacer()
                            Text("\(Int(jpegQuality * 100))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $jpegQuality, in: 0.4...1.0, step: 0.05)
                    }
                }

                Toggle("Export selected page only", isOn: $selectedPageOnly)
            }
            .formStyle(.grouped)

            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Choose Folder…") {
                    guard let value = Int(dpiText), (36...600).contains(value) else {
                        errorMessage = "Enter a resolution from 36 to 600 DPI."
                        return
                    }
                    errorMessage = nil
                    showingFolderPicker = true
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 470, height: format == .jpeg ? 430 : 365)
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder):
                model.exportImages(
                    to: folder,
                    format: format,
                    dpi: Int(dpiText) ?? 144,
                    quality: jpegQuality,
                    selectedPageOnly: selectedPageOnly
                )
                model.activeSheet = nil
                dismiss()
            case .failure(let error):
                errorMessage = "Could not choose a folder: \(error.localizedDescription)"
            }
        }
    }
}

struct SignatureSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [SignatureStroke] = []
    @State private var signatureName = "My Signature"
    @State private var selectedSavedSignatureID: UUID?
    @State private var signaturePendingDeletion: SavedSignature?
    @State private var showingDeleteConfirmation = false

    private var selectedSavedSignature: SavedSignature? {
        model.savedSignatures.first { $0.id == selectedSavedSignatureID }
    }

    private var canPlaceSignature: Bool {
        !strokes.isEmpty || selectedSavedSignature != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "signature")
                    .font(.system(size: 24))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add Signature").font(.title3.bold())
                    Text("Draw a signature, save it on this Mac, and place it on page \(model.selectedPage + 1).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("Draw your signature").font(.headline)
                Spacer()
                Button("Clear") {
                    strokes.removeAll()
                    selectedSavedSignatureID = nil
                }
                .disabled(strokes.isEmpty)
            }

            SignaturePad(strokes: $strokes) {
                selectedSavedSignatureID = nil
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary, lineWidth: 1))

            HStack(spacing: 10) {
                TextField("Signature name", text: $signatureName)
                    .textFieldStyle(.roundedBorder)
                Button("Save for Later") {
                    if let saved = model.saveSignature(name: signatureName, strokes: strokes) {
                        selectedSavedSignatureID = saved.id
                    }
                }
                .disabled(strokes.isEmpty || signatureName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !model.savedSignatures.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Saved on this Mac").font(.headline)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(model.savedSignatures) { signature in
                                ZStack(alignment: .topTrailing) {
                                    Button {
                                        strokes.removeAll()
                                        signatureName = signature.name
                                        selectedSavedSignatureID = signature.id
                                    } label: {
                                        VStack(spacing: 4) {
                                            SignatureInk(strokes: signature.strokes)
                                                .frame(width: 116, height: 38)
                                            Text(signature.name)
                                                .font(.caption)
                                                .lineLimit(1)
                                        }
                                        .padding(8)
                                        .frame(width: 136, height: 66)
                                        .background(selectedSavedSignatureID == signature.id ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selectedSavedSignatureID == signature.id ? Color.accentColor : .clear, lineWidth: 1.5))
                                    }
                                    .buttonStyle(.plain)

                                    Button(role: .destructive) {
                                        signaturePendingDeletion = signature
                                        showingDeleteConfirmation = true
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 16, weight: .semibold))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.secondary)
                                            .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(signature.name)")
                                    .padding(4)
                                }
                                .contextMenu {
                                    Button("Remove Signature", systemImage: "trash", role: .destructive) {
                                        signaturePendingDeletion = signature
                                        showingDeleteConfirmation = true
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 72)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Place on PDF") {
                    let signatureStrokes = strokes.isEmpty ? (selectedSavedSignature?.strokes ?? []) : strokes
                    let name = selectedSavedSignature?.name ?? signatureName
                    if model.placeSignature(strokes: signatureStrokes, name: name) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canPlaceSignature)
            }
        }
        .padding(24)
        .frame(width: 560)
        .alert("Remove saved signature?", isPresented: $showingDeleteConfirmation, presenting: signaturePendingDeletion) { signature in
            Button("Remove", role: .destructive) {
                if model.removeSavedSignature(id: signature.id), selectedSavedSignatureID == signature.id {
                    selectedSavedSignatureID = nil
                }
                signaturePendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                signaturePendingDeletion = nil
            }
        } message: { signature in
            Text("\u{201C}\(signature.name)\u{201D} will be removed from this Mac.")
        }
    }
}

private struct SignaturePad: View {
    @Binding var strokes: [SignatureStroke]
    var onBeginDrawing: () -> Void
    @State private var currentPoints: [SignaturePoint] = []

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.white
                SignatureInk(strokes: strokes + (currentPoints.isEmpty ? [] : [SignatureStroke(points: currentPoints)]))
                if strokes.isEmpty && currentPoints.isEmpty {
                    Text("Draw with your mouse or trackpad")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = max(1, geometry.size.width)
                        let height = max(1, geometry.size.height)
                        let point = SignaturePoint(
                            x: min(1, max(0, value.location.x / width)),
                            y: min(1, max(0, value.location.y / height))
                        )
                        if currentPoints.isEmpty {
                            onBeginDrawing()
                            currentPoints = [point]
                        } else if let last = currentPoints.last {
                            let dx = point.x - last.x
                            let dy = point.y - last.y
                            if dx * dx + dy * dy > 0.00001 { currentPoints.append(point) }
                        }
                    }
                    .onEnded { _ in
                        if !currentPoints.isEmpty { strokes.append(SignatureStroke(points: currentPoints)) }
                        currentPoints.removeAll()
                    }
            )
        }
    }
}

private struct SignatureInk: View {
    let strokes: [SignatureStroke]

    var body: some View {
        Canvas { context, size in
            let lineWidth = max(2, size.height * 0.045)
            for stroke in strokes where !stroke.points.isEmpty {
                let points = stroke.points.map {
                    CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height)
                }
                if points.count == 1, let point = points.first {
                    let dot = CGRect(x: point.x - lineWidth / 2, y: point.y - lineWidth / 2, width: lineWidth, height: lineWidth)
                    context.fill(Path(ellipseIn: dot), with: .color(.black))
                } else {
                    var path = Path()
                    path.addLines(points)
                    context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

struct CommentSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.isEditingComment ? "Edit Comment" : "Add Comment").font(.title3.bold())
            Text("Comments are saved as standard PDF sticky notes and can be opened in other PDF readers.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $model.commentDraft)
                .font(.body)
                .frame(minHeight: 110)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary, lineWidth: 1))
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button(model.isEditingComment ? "Save Comment" : "Add Comment") {
                    model.saveComment()
                    if model.activeSheet == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480, height: 290)
    }
}

struct PDFComparisonSheet: View {
    let report: PDFComparisonReport?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PDF Comparison").font(.title3.bold())
            Text("This report compares selectable page text. It does not detect visual changes to images, layout, or annotation appearance.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let report {
                Text("\(report.changedPages.count) changed · \(report.addedPages.count) added · \(report.removedPages.count) removed")
                    .font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(report.pageDifferences) { difference in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pageDifferenceTitle(difference))
                                    .font(.subheadline.bold())
                                if !difference.textDifference.removedWords.isEmpty {
                                    Text("− " + difference.textDifference.removedWords.joined(separator: " "))
                                        .foregroundStyle(.red)
                                }
                                if !difference.textDifference.addedWords.isEmpty {
                                    Text("+ " + difference.textDifference.addedWords.joined(separator: " "))
                                        .foregroundStyle(.green)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                        if !report.hasChanges {
                            Text("No text differences found.").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520, height: 500)
    }

    private func pageDifferenceTitle(_ difference: PDFPageDifference) -> String {
        switch difference.kind {
        case .unchanged: "Page \(difference.originalPageNumber ?? 0) — unchanged"
        case .changed: "Page \(difference.originalPageNumber ?? 0) → Page \(difference.revisedPageNumber ?? 0) — changed"
        case .added: "Page \(difference.revisedPageNumber ?? 0) — added"
        case .removed: "Page \(difference.originalPageNumber ?? 0) — removed"
        }
    }
}

private enum CompressionPreset: String, CaseIterable, Identifiable {
    case preserveStructure = "Optimize images"
    case rasterize = "Rasterize all pages"

    var id: Self { self }
}

struct PDFCompressionSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset: CompressionPreset = .preserveStructure
    @State private var dpi = 150.0
    @State private var quality = 0.75

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Compress PDF").font(.title3.bold())
            Picker("Method", selection: $preset) {
                ForEach(CompressionPreset.allCases) { option in Text(option.rawValue).tag(option) }
            }
            .pickerStyle(.segmented)
            if preset == .preserveStructure {
                Text("PDFKit re-encodes and downsamples embedded images. Text, links, forms, and comments stay selectable. Image quality may decrease.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("This method turns each page into a JPEG image. Text, forms, links, and comments will no longer be separately selectable or interactive.")
                    .font(.callout).foregroundStyle(.orange)
                HStack {
                    Text("Resolution")
                    Slider(value: $dpi, in: 72...300, step: 12)
                    Text("\(Int(dpi)) DPI").monospacedDigit().frame(width: 62, alignment: .trailing)
                }
                HStack {
                    Text("JPEG quality")
                    Slider(value: $quality, in: 0.35...0.95, step: 0.05)
                    Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 62, alignment: .trailing)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save Compressed Copy…") {
                    let mode: AcrobackPDFConversion.CompressionMode = preset == .preserveStructure
                        ? .pdfKitImageOptimization
                        : .rasterized(dpi: dpi, jpegQuality: quality)
                    model.compressCurrentPDF(mode: mode)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520, height: preset == .preserveStructure ? 270 : 360)
    }
}

struct PDFSecuritySheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var userPassword = ""
    @State private var ownerPassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Password Protect PDF").font(.title3.bold())
            Text("Create a separate encrypted copy. The user password opens it; the owner password controls changes to security settings.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password to open the PDF", text: $userPassword)
                .textFieldStyle(.roundedBorder)
            SecureField("Owner password", text: $ownerPassword)
                .textFieldStyle(.roundedBorder)
            Text("Use two different passwords and store them safely. Acroback does not retain either password.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save Protected Copy…") {
                    model.protectCurrentPDF(userPassword: userPassword, ownerPassword: ownerPassword)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(userPassword.isEmpty || ownerPassword.isEmpty || userPassword == ownerPassword)
            }
        }
        .padding(24)
        .frame(width: 500, height: 300)
    }
}

struct OfficeConversionSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    private var inputIsPDF: Bool { model.officeInputURL?.pathExtension.lowercased() == "pdf" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Office Conversion").font(.title3.bold())
            if let result = model.officeConversionResult {
                Label("Converted \(result.outputURL.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(result.outputByteCount), countStyle: .file)) saved")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Conversion notes").font(.subheadline.bold())
                ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                    Text("• \(note)").font(.callout).foregroundStyle(.secondary)
                }
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else {
                Text(model.officeInputURL?.lastPathComponent ?? "No source selected")
                    .font(.callout.bold())
                    .lineLimit(1)
                Text("This feature requires LibreOffice installed on this Mac. Office-to-PDF layout can shift when fonts or Office-specific features differ.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if inputIsPDF {
                    Button("Convert to Word (.docx)") { model.runOfficeConversion(to: .docx) }
                    Button("Convert to Excel (.xlsx)") { model.runOfficeConversion(to: .xlsx) }
                    Button("Convert to PowerPoint (.pptx)") { model.runOfficeConversion(to: .pptx) }
                    Text("Word layout may need repair. Excel places extracted page text in one row per page. PowerPoint uses full-page images, which are not editable.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Convert Office document to PDF") { model.runOfficeConversion(to: .pdf) }
                    Text("Supported inputs: Word, Excel, and PowerPoint files, including their OpenDocument formats.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = model.officeConversionError {
                    Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                HStack { Spacer(); Button("Cancel") { dismiss() } }
            }
        }
        .padding(24)
        .frame(width: 500, height: model.officeConversionResult == nil ? 420 : 300)
    }
}

struct TextAnnotationEditorSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.isEditingEmbeddedText ? "Edit PDF Text" : "Edit Text").font(.title3.bold())
            Text(model.isEditingEmbeddedText
                 ? "Replaces the selected PDF text in place. The original position, size, and color are kept; Helvetica is used if the embedded font lacks replacement characters."
                 : "Change the text and style here. Double-click the text to edit it; drag the outline to move or resize it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $model.textDraft)
                .font(.body)
                .frame(minHeight: 82)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary, lineWidth: 1))
            if model.needsManualEmbeddedTextEntry {
                Text("This PDF’s text map is unreadable. Type the replacement; Acroback will target the selected area.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !model.isEditingEmbeddedText {
                TextStyleControls(model: model)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Save Changes") {
                    if model.saveTextEdit() { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480, height: model.isEditingEmbeddedText ? 290 : 470)
    }
}

struct AddTextSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "textformat").font(.system(size: 23)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add Text").font(.title3.bold())
                    Text("Place text on page \(model.selectedPage + 1). Select it to edit, then drag the outline or handles to move and resize it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("Type your text", text: $model.textDraft)
                .textFieldStyle(.roundedBorder)
            TextStyleControls(model: model)
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Add Text") {
                    model.placeTextAnnotation()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440, height: 390)
    }
}

struct TextStyleControls: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Picker("Font", selection: $model.textFontFamily) {
                    ForEach(model.fontFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 7) {
                    Text("Size")
                    TextField("16", value: $model.textFontSize, format: .number.precision(.fractionLength(0)))
                        .frame(width: 52)
                        .textFieldStyle(.roundedBorder)
                    Text("pt").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 16) {
                Toggle("Bold", isOn: $model.textIsBold).toggleStyle(.checkbox)
                Toggle("Italic", isOn: $model.textIsItalic).toggleStyle(.checkbox)
                ColorPicker("Color", selection: $model.textColor, supportsOpacity: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

struct HistoryItem: Identifiable {
    let id = UUID()
    let title: String
    let time: Date
}

struct ContentView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if model.document == nil {
                welcome
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    PDFCanvas(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Text(model.status).lineLimit(1)
                Spacer()
                if model.document != nil { Text("\(model.selectedPage + 1) / \(model.pageCount)") }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .exportImages:
                ExportImagesSheet(model: model)
            case .addText:
                AddTextSheet(model: model)
            case .editText:
                TextAnnotationEditorSheet(model: model)
            case .signature:
                SignatureSheet(model: model)
            case .comment:
                CommentSheet(model: model)
            case .comparison:
                PDFComparisonSheet(report: model.comparisonReport)
            case .compression:
                PDFCompressionSheet(model: model)
            case .security:
                PDFSecuritySheet(model: model)
            case .officeConversion:
                OfficeConversionSheet(model: model)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            tool("Open", icon: "doc", action: model.openPDF)
            tool("Save", icon: "square.and.arrow.down", action: model.save, disabled: model.document == nil)
            tool("Save As", icon: "doc.on.doc", action: model.saveAs, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Pages", icon: "plus.square.on.square", action: model.appendPDF, disabled: model.document == nil)
            tool("Remove", icon: "trash", action: model.deleteSelectedPage, disabled: model.document == nil || model.pageCount <= 1)
            tool("Rotate", icon: "rotate.right", action: model.rotateSelectedPage, disabled: model.document == nil)
            tool("Export Images", icon: "photo", action: model.presentImageExport, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Text", icon: "textformat", action: model.addText, disabled: model.document == nil)
            tool("Add Image", icon: "photo.badge.plus", action: model.addImage, disabled: model.document == nil)
            tool("Sign", icon: "signature", action: model.presentSignatureSheet, disabled: model.document == nil)
            tool("Edit Text", icon: "pencil", action: model.editSelectedText, disabled: model.document == nil)
            Menu {
                Button("Highlight Selection") { model.addMarkup(.highlight) }
                Button("Underline Selection") { model.addMarkup(.underline) }
                Button("Strikethrough Selection") { model.addMarkup(.strikethrough) }
                Divider()
                Button("Add Comment…", action: model.addComment)
                if let annotation = model.selectedAnnotation, isStickyNote(annotation) {
                    Button("Edit Selected Comment…", action: model.editSelectedComment)
                }
            } label: {
                Label("Comments", systemImage: "text.bubble")
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .disabled(model.document == nil)
            Menu {
                Section("OCR") {
                    Button("Create Searchable PDF…", action: model.exportSearchablePDF)
                        .disabled(model.document == nil)
                    Button("Extract OCR Text…", action: model.exportOCRText)
                        .disabled(model.document == nil)
                }
                Section("Convert") {
                    Button("Export PDF as Text…", action: model.exportPDFAsText)
                        .disabled(model.document == nil)
                    Button("Export PDF as RTF…", action: model.exportPDFAsRTF)
                        .disabled(model.document == nil)
                    Button("Convert Images to PDF…", action: model.convertImagesToPDF)
                    Button("Convert Text or RTF to PDF…", action: model.convertTextOrRTFToPDF)
                    Button("Convert Office or PDF…", action: model.presentOfficeConversion)
                    Button("Export Pages as Images…", action: model.presentImageExport)
                        .disabled(model.document == nil)
                }
                Section("Compare and Compress") {
                    Button("Compare with Another PDF…", action: model.compareWithAnotherPDF)
                        .disabled(model.document == nil)
                    Button("Compress PDF…", action: model.presentCompression)
                        .disabled(model.document == nil)
                }
                Section("Security") {
                    Button("Password Protect PDF…") { model.activeSheet = .security }
                        .disabled(model.document == nil)
                    Button("Remove Document Metadata…", action: model.clearDocumentMetadata)
                        .disabled(model.document == nil)
                }
            } label: {
                Label("Tools", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            Spacer(minLength: 0)
            tool("Undo", icon: "arrow.uturn.backward", action: model.undo, disabled: !model.canUndo)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private func tool(_ title: String, icon: String, action: @escaping () -> Void, disabled: Bool = false) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(disabled)
        .help(title)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.richtext").font(.system(size: 52)).foregroundStyle(.blue)
            Text("Acroback").font(.largeTitle.bold())
            Text("A focused PDF workspace for macOS").foregroundStyle(.secondary)
            Button("Open a PDF…", action: model.openPDF).keyboardShortcut("o", modifiers: .command)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pages").font(.headline)
                Spacer()
                Button { model.moveSelectedPage(-1) } label: { Image(systemName: "arrow.up") }
                    .disabled(model.selectedPage <= 0).help("Move page up")
                Button { model.moveSelectedPage(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(model.selectedPage >= model.pageCount - 1).help("Move page down")
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 8) {
                    if let document = model.document {
                        ForEach(0..<document.pageCount, id: \.self) { index in
                            if let page = document.page(at: index) {
                                PageThumbnail(page: page, index: index + 1, selected: index == model.selectedPage)
                                    .id("\(model.revision)-\(index)")
                                    .onTapGesture { model.selectPage(index) }
                            }
                        }
                    }
                }
                .padding(10)
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Label("Edit history", systemImage: "clock.arrow.circlepath").font(.caption.bold())
                if model.history.isEmpty {
                    Text("Changes you make appear here.").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(model.history.prefix(4)) { item in
                        Text(item.title).font(.caption2).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(width: 190)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

struct PageThumbnail: View {
    let page: PDFPage
    let index: Int
    let selected: Bool

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: page.thumbnail(of: NSSize(width: 140, height: 180), for: .mediaBox))
                .resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity).frame(height: 155)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            Text("Page \(index)").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.14) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
    }
}

struct PDFCanvas: NSViewRepresentable {
    @ObservedObject var model: EditorModel

    func makeNSView(context: Context) -> InteractivePDFView {
        let view = InteractivePDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = NSColor(calibratedWhite: 0.23, alpha: 1)
        view.onAnnotationClick = { [weak model] annotation, page in model?.selectAnnotation(annotation, on: page) }
        view.onAnnotationDoubleClick = { [weak model] annotation, page in
            model?.selectAnnotation(annotation, on: page)
            if isStickyNote(annotation) {
                model?.editSelectedComment()
            } else {
                model?.editSelectedText()
            }
        }
        view.onAnnotationDragBegan = { [weak model] in model?.annotationDragBegan() }
        view.onAnnotationDragEnded = { [weak model] annotation, page, resized in
            model?.annotationDragEnded(annotation, on: page, resized: resized)
        }
        view.onPageChange = { [weak model] page in
            guard let model, let document = model.document else { return }
            if let index = document.index(for: page) as Int?, index != NSNotFound { model.selectedPage = index }
        }
        model.pdfView = view
        view.document = model.document
        view.updateSelection(model.selectedAnnotation, on: model.selectedAnnotation?.page)
        return view
    }

    func updateNSView(_ nsView: InteractivePDFView, context: Context) {
        if nsView.document !== model.document {
            nsView.document = model.document
            if let document = model.document, let page = document.page(at: model.selectedPage) {
                nsView.go(to: page)
            }
        }
        nsView.updateSelection(model.selectedAnnotation, on: model.selectedAnnotation?.page)
        nsView.needsDisplay = true
    }
}

final class InteractivePDFView: PDFView {
    var onAnnotationClick: ((PDFAnnotation?, PDFPage?) -> Void)?
    var onAnnotationDoubleClick: ((PDFAnnotation, PDFPage) -> Void)?
    var onAnnotationDragBegan: (() -> Void)?
    var onAnnotationDragEnded: ((PDFAnnotation, PDFPage, Bool) -> Void)?
    var onPageChange: ((PDFPage) -> Void)?

    private weak var selectedAnnotation: PDFAnnotation?
    private weak var selectedPage: PDFPage?
    private lazy var selectionOverlay = AnnotationSelectionOverlayView()

    private enum ResizeHandle: CaseIterable {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left

        var movesMinX: Bool { self == .bottomLeft || self == .left || self == .topLeft }
        var movesMaxX: Bool { self == .bottomRight || self == .right || self == .topRight }
        var movesMinY: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
        var movesMaxY: Bool { self == .topLeft || self == .top || self == .topRight }
    }

    private enum DragOperation {
        case move
        case resize(ResizeHandle)
    }

    private struct AnnotationDrag {
        let annotation: PDFAnnotation
        let page: PDFPage
        let startPoint: CGPoint
        let startingBounds: CGRect
        let operation: DragOperation
        var didCheckpoint = false
        var didMove = false
    }

    private var annotationDrag: AnnotationDrag?
    private var selectionEventMonitor: Any?
    private weak var lastTextSelectionPage: PDFPage?
    private var lastTextSelectionBounds: CGRect?
    private var textSelectionDrag: (page: PDFPage, start: CGPoint, current: CGPoint)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, selectionEventMonitor == nil else { return }
        selectionEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.recordTextSelectionMouseEvent(event)
            return event
        }
    }

    deinit {
        if let selectionEventMonitor {
            NSEvent.removeMonitor(selectionEventMonitor)
        }
    }

    func textSelectionBounds(on page: PDFPage) -> CGRect? {
        guard lastTextSelectionPage === page else { return nil }
        return lastTextSelectionBounds
    }

    private func recordTextSelectionMouseEvent(_ event: NSEvent) {
        guard let window else { return }
        if let eventWindow = event.window, eventWindow !== window { return }
        let viewPoint = convert(event.locationInWindow, from: nil)

        switch event.type {
        case .leftMouseDown:
            // The local monitor also sees clicks on the toolbar. Preserve the
            // last PDF drag selection when the user clicks Edit Text there.
            guard bounds.contains(viewPoint) else { return }
            textSelectionDrag = nil
            lastTextSelectionPage = nil
            lastTextSelectionBounds = nil
            if resizeHandle(at: viewPoint) != nil || annotationHit(at: viewPoint) != nil { return }
            guard let page = page(for: viewPoint, nearest: false) else { return }
            let pagePoint = convert(viewPoint, to: page)
            textSelectionDrag = (page, pagePoint, pagePoint)
        case .leftMouseDragged:
            guard let drag = textSelectionDrag,
                  let page = page(for: viewPoint, nearest: true),
                  page === drag.page else { return }
            textSelectionDrag = (drag.page, drag.start, convert(viewPoint, to: drag.page))
        case .leftMouseUp:
            guard let drag = textSelectionDrag else { return }
            textSelectionDrag = nil
            guard let page = page(for: viewPoint, nearest: true), page === drag.page else { return }
            let end = convert(viewPoint, to: drag.page)
            var selection = CGRect(x: drag.start.x, y: drag.start.y,
                                   width: end.x - drag.start.x, height: end.y - drag.start.y).standardized
            guard selection.width + selection.height > 3 else { return }
            if selection.width < 3 {
                selection = CGRect(x: selection.midX - 2, y: selection.minY,
                                   width: 4, height: selection.height)
            }
            if selection.height < 3 {
                selection = CGRect(x: selection.minX, y: selection.midY - 8,
                                   width: selection.width, height: 16)
            }
            lastTextSelectionPage = drag.page
            lastTextSelectionBounds = selection
        default:
            break
        }
    }

    func updateSelection(_ annotation: PDFAnnotation?, on page: PDFPage?) {
        selectedAnnotation = annotation
        selectedPage = annotation == nil ? nil : page
        if let page { annotationsChanged(on: page) }
        attachSelectionOverlay()
    }

    override func layout() {
        super.layout()
        attachSelectionOverlay()
    }

    private func attachSelectionOverlay() {
        guard let documentView else { return }
        // The document view scrolls with the page, so the selection chrome follows it.
        selectionOverlay.canvas = self
        selectionOverlay.autoresizingMask = [.width, .height]
        if selectionOverlay.superview !== documentView {
            selectionOverlay.removeFromSuperview()
            documentView.addSubview(selectionOverlay, positioned: .above, relativeTo: nil)
        }
        selectionOverlay.frame = documentView.bounds
        selectionOverlay.needsDisplay = true
    }

    private func invalidateSelectedPage() {
        needsDisplay = true
        selectionOverlay.needsDisplay = true
    }

    fileprivate func drawSelectionOverlay(in overlay: NSView) {
        guard let viewRect = selectionRectInView else { return }
        let rect = overlay.convert(viewRect, from: self).insetBy(dx: -1, dy: -1)
        NSColor.systemBlue.withAlphaComponent(0.12).setFill()
        NSBezierPath(rect: rect).fill()
        NSColor.systemBlue.withAlphaComponent(0.92).setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 1.25
        outline.stroke()

        for handle in ResizeHandle.allCases {
            let viewHandleRect = handleRect(for: handle, in: viewRect)
            let handleRect = overlay.convert(viewHandleRect, from: self)
            NSColor.white.withAlphaComponent(0.96).setFill()
            NSBezierPath(roundedRect: handleRect, xRadius: 2, yRadius: 2).fill()
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(roundedRect: handleRect, xRadius: 2, yRadius: 2)
            border.lineWidth = 1.25
            border.stroke()
        }
    }

    private var selectionRectInView: CGRect? {
        guard let selectedAnnotation, let selectedPage,
              selectedAnnotation.page === selectedPage else { return nil }
        return convert(selectedAnnotation.bounds, from: selectedPage)
    }

    private func handleRect(for handle: ResizeHandle, in rect: CGRect) -> CGRect {
        let center: CGPoint
        switch handle {
        case .bottomLeft: center = CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: center = CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: center = CGPoint(x: rect.maxX, y: rect.minY)
        case .right: center = CGPoint(x: rect.maxX, y: rect.midY)
        case .topRight: center = CGPoint(x: rect.maxX, y: rect.maxY)
        case .top: center = CGPoint(x: rect.midX, y: rect.maxY)
        case .topLeft: center = CGPoint(x: rect.minX, y: rect.maxY)
        case .left: center = CGPoint(x: rect.minX, y: rect.midY)
        }
        return CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
    }

    private func resizeHandle(at viewPoint: CGPoint) -> ResizeHandle? {
        guard let rect = selectionRectInView else { return nil }
        return ResizeHandle.allCases.first {
            handleRect(for: $0, in: rect).insetBy(dx: -3, dy: -3).contains(viewPoint)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // NSView.hitTest receives a point in the superview's coordinate space;
        // PDFView's page lookup expects its own view coordinates.
        let viewPoint = superview.map { convert(point, from: $0) } ?? point
        if resizeHandle(at: viewPoint) != nil || annotationHit(at: viewPoint) != nil {
            // PDFKit's page subviews otherwise receive these events first, which
            // lets FreeText's inline editor take over before we can start a drag.
            return self
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let annotation = selectedAnnotation, let page = selectedPage,
           let handle = resizeHandle(at: point) {
            onAnnotationClick?(annotation, page)
            annotationDrag = AnnotationDrag(
                annotation: annotation,
                page: page,
                startPoint: convert(point, to: page),
                startingBounds: annotation.bounds,
                operation: .resize(handle)
            )
            return
        }
        if let (page, annotation, pagePoint) = annotationHit(at: point) {
            onAnnotationClick?(annotation, page)
            onPageChange?(page)
            selectedAnnotation = annotation
            selectedPage = page
            invalidateSelectedPage()
            if event.clickCount >= 2, isFreeTextAnnotation(annotation) {
                onAnnotationDoubleClick?(annotation, page)
                annotationDrag = nil
                return
            }
            annotationDrag = AnnotationDrag(
                annotation: annotation,
                page: page,
                startPoint: pagePoint,
                startingBounds: annotation.bounds,
                operation: .move
            )
            return
        } else if let page = page(for: point, nearest: false) {
            onAnnotationClick?(nil, page)
            onPageChange?(page)
            selectedAnnotation = nil
            selectedPage = nil
            invalidateSelectedPage()
        } else {
            onAnnotationClick?(nil, nil)
            selectedAnnotation = nil
            selectedPage = nil
            invalidateSelectedPage()
        }
        annotationDrag = nil
        super.mouseDown(with: event)
    }

    private func annotationHit(at viewPoint: NSPoint) -> (PDFPage, PDFAnnotation, CGPoint)? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let pagePoint = convert(viewPoint, to: page)
        guard let annotation = page.annotation(at: pagePoint) ?? page.annotations.reversed().first(where: {
            $0.bounds.insetBy(dx: -3, dy: -3).contains(pagePoint)
        }) else { return nil }
        return (page, annotation, pagePoint)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag = annotationDrag else {
            super.mouseDragged(with: event)
            return
        }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let pagePoint = convert(viewPoint, to: drag.page)
        let dx = pagePoint.x - drag.startPoint.x
        let dy = pagePoint.y - drag.startPoint.y
        guard abs(dx) > 0.2 || abs(dy) > 0.2 else { return }
        if !drag.didCheckpoint {
            onAnnotationDragBegan?()
            drag.didCheckpoint = true
        }
        switch drag.operation {
        case .move:
            drag.annotation.bounds = movedBounds(
                from: drag.startingBounds,
                by: CGPoint(x: dx, y: dy),
                pageBounds: drag.page.bounds(for: .mediaBox)
            )
        case .resize(let handle):
            drag.annotation.bounds = resizedBounds(
                from: drag.startingBounds,
                by: CGPoint(x: dx, y: dy),
                with: handle,
                annotation: drag.annotation,
                pageBounds: drag.page.bounds(for: .mediaBox)
            )
        }
        drag.didMove = true
        annotationDrag = drag
        annotationsChanged(on: drag.page)
        invalidateSelectedPage()
    }

    override func mouseUp(with event: NSEvent) {
        if let drag = annotationDrag {
            annotationDrag = nil
            if drag.didMove {
                onAnnotationDragEnded?(drag.annotation, drag.page, isResize(drag.operation))
            }
            return
        }
        super.mouseUp(with: event)
    }

    private func isResize(_ operation: DragOperation) -> Bool {
        if case .resize = operation { return true }
        return false
    }

    private func movedBounds(from startingBounds: CGRect, by delta: CGPoint, pageBounds: CGRect) -> CGRect {
        let proposed = startingBounds.offsetBy(dx: delta.x, dy: delta.y)
        let maxX = max(pageBounds.minX, pageBounds.maxX - proposed.width)
        let maxY = max(pageBounds.minY, pageBounds.maxY - proposed.height)
        return CGRect(
            x: min(max(proposed.minX, pageBounds.minX), maxX),
            y: min(max(proposed.minY, pageBounds.minY), maxY),
            width: proposed.width,
            height: proposed.height
        )
    }

    private func resizedBounds(from startingBounds: CGRect, by delta: CGPoint, with handle: ResizeHandle,
                               annotation: PDFAnnotation, pageBounds: CGRect) -> CGRect {
        var minX = startingBounds.minX
        var maxX = startingBounds.maxX
        var minY = startingBounds.minY
        var maxY = startingBounds.maxY
        let fontSize = annotation.font?.pointSize ?? 12
        let minimumWidth = max(24, fontSize * 2)
        let minimumHeight = max(20, fontSize * 1.3)

        if handle.movesMinX { minX = max(pageBounds.minX, min(minX + delta.x, maxX - minimumWidth)) }
        if handle.movesMaxX { maxX = min(pageBounds.maxX, max(maxX + delta.x, minX + minimumWidth)) }
        if handle.movesMinY { minY = max(pageBounds.minY, min(minY + delta.y, maxY - minimumHeight)) }
        if handle.movesMaxY { maxY = min(pageBounds.maxY, max(maxY + delta.y, minY + minimumHeight)) }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

private final class AnnotationSelectionOverlayView: NSView {
    weak var canvas: InteractivePDFView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        canvas?.drawSelectionOverlay(in: self)
    }
}

final class ImagePDFAnnotation: PDFAnnotation {
    private let image: CGImage

    init(bounds: CGRect, image: CGImage) {
        self.image = image
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        color = .clear
        border = PDFBorder()
    }

    required init?(coder: NSCoder) { return nil }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}
