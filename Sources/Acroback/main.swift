import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum EditorSheet: String, Identifiable {
    case exportImages
    case editText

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

    private struct Snapshot {
        let data: Data
        let description: String
    }
    private var snapshots: [Snapshot] = []
    private var annotationBeingEdited: PDFAnnotation?
    private var selectedAnnotationPageIndex: Int?
    weak var pdfView: InteractivePDFView?

    var pageCount: Int { document?.pageCount ?? 0 }
    var canUndo: Bool { !snapshots.isEmpty }

    func openPDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Open PDF"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    func load(_ url: URL) {
        guard let pdf = PDFDocument(url: url) else {
            status = "Could not open that PDF."
            return
        }
        document = pdf
        fileURL = url
        selectedPage = 0
        snapshots.removeAll()
        history.removeAll()
        selectedAnnotation = nil
        selectedAnnotationPageIndex = nil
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
            status = "Saved \(target.lastPathComponent)"
        } catch {
            status = "Save failed: \(error.localizedDescription)"
        }
    }

    func saveAs() {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " copy.pdf"
        guard panel.runModal() == .OK, let url = panel.url,
              let data = document.dataRepresentation() else { return }
        do {
            try data.write(to: url, options: .atomic)
            fileURL = url
            status = "Exported \(url.lastPathComponent)"
        } catch { status = "Export failed: \(error.localizedDescription)" }
    }

    func checkpoint(_ description: String) {
        guard let data = document?.dataRepresentation() else { return }
        snapshots.append(Snapshot(data: data, description: description))
        history.insert(HistoryItem(title: description, time: Date()), at: 0)
        if snapshots.count > 25 { snapshots.removeFirst() }
        if history.count > 25 { history.removeLast() }
    }

    func undo() {
        guard let last = snapshots.popLast(), let restored = PDFDocument(data: last.data) else { return }
        document = restored
        selectedAnnotation = nil
        selectedAnnotationPageIndex = nil
        revision += 1
        if !history.isEmpty { history.removeFirst() }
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
        checkpoint("Removed page \(selectedPage + 1)")
        document.removePage(at: selectedPage)
        selectedPage = min(selectedPage, document.pageCount - 1)
        revision += 1
        status = "Removed a page · \(document.pageCount) pages left"
    }

    func moveSelectedPage(_ delta: Int) {
        guard let document, let page = document.page(at: selectedPage) else { return }
        let newIndex = selectedPage + delta
        guard newIndex >= 0, newIndex < document.pageCount else { return }
        checkpoint("Moved page \(selectedPage + 1) to position \(newIndex + 1)")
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
        guard let document, let page = document.page(at: selectedPage) else { return }
        let alert = NSAlert()
        alert.messageText = "Add text to page \(selectedPage + 1)"
        alert.informativeText = "Adds an editable text annotation in the center of the page."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        field.placeholderString = "Type your text"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add Text")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        checkpoint("Added text annotation")
        let bounds = page.bounds(for: .mediaBox)
        let box = CGRect(x: bounds.midX - 120, y: bounds.midY - 18, width: 240, height: 36)
        let annotation = PDFAnnotation(bounds: box, forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = NSFont.systemFont(ofSize: 16)
        annotation.fontColor = .black
        annotation.color = .clear
        annotation.border = PDFBorder()
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = selectedPage
        revision += 1
        status = "Added text annotation · drag it to reposition"
    }

    func editSelectedText() {
        guard let annotation = selectedAnnotation else {
            let selectedText = pdfView?.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            status = selectedText.isEmpty
                ? "Select a text annotation added in Acroback first."
                : "That text is embedded in the PDF. Acroback can edit text annotations it adds, but not embedded text yet."
            return
        }
        guard annotation.type == PDFAnnotationSubtype.freeText.rawValue else {
            status = "Select a text annotation added in Acroback to edit its text."
            return
        }
        annotationBeingEdited = annotation
        textDraft = annotation.contents ?? ""
        activeSheet = .editText
    }

    func saveTextEdit() {
        guard let annotation = annotationBeingEdited,
              let document,
              let pageIndex = selectedAnnotationPageIndex,
              let page = document.page(at: pageIndex) else { return }
        let text = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            status = "Text cannot be empty."
            return
        }
        checkpoint("Edited text annotation")
        let updated = PDFAnnotation(bounds: annotation.bounds, forType: .freeText, withProperties: nil)
        updated.contents = text
        updated.font = annotation.font ?? NSFont.systemFont(ofSize: 16)
        updated.fontColor = annotation.fontColor ?? .black
        updated.color = annotation.color
        updated.border = annotation.border
        page.removeAnnotation(annotation)
        page.addAnnotation(updated)
        selectedAnnotation = updated
        annotationBeingEdited = nil
        activeSheet = nil
        revision += 1
        pdfView?.needsDisplay = true
        status = "Updated text annotation"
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
        status = annotation.type == PDFAnnotationSubtype.freeText.rawValue
            ? "Selected text annotation · choose Edit Text to change it"
            : "Selected image annotation"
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
        status = "Placed image annotation · move it with the arrow controls"
    }

    func moveSelectedAnnotation(dx: CGFloat, dy: CGFloat) {
        guard let annotation = selectedAnnotation else {
            status = "Click an annotation to select it, then use the move controls."
            return
        }
        checkpoint("Moved annotation")
        annotation.bounds = annotation.bounds.offsetBy(dx: dx, dy: dy)
        revision += 1
        status = "Moved selected annotation"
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
                guard let page = document.page(at: index) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let size = NSSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = size
                NSGraphicsContext.saveGraphicsState()
                let graphicsContext = NSGraphicsContext(bitmapImageRep: rep)!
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
                guard let data = rep.representation(using: format.bitmapType, properties: properties) else { continue }
                let output = folder.appendingPathComponent(String(format: "page-%03d.%@", index + 1, format.fileExtension))
                try data.write(to: output, options: .atomic)
            }
            status = "Exported \(indices.count) page image(s) to \(folder.lastPathComponent)"
        } catch { status = "Image export failed: \(error.localizedDescription)" }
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

struct TextAnnotationEditorSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit Text Annotation").font(.title3.bold())
            Text("This edits text annotations added in Acroback. Text embedded in the original PDF is not directly editable yet.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $model.textDraft)
                .font(.body)
                .frame(minHeight: 112)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary, lineWidth: 1))
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Save Changes") {
                    model.saveTextEdit()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480, height: 340)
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
            case .editText:
                TextAnnotationEditorSheet(model: model)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            tool("Open", icon: "doc", action: model.openPDF)
            tool("Save", icon: "square.and.arrow.down", action: model.save, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Pages", icon: "plus.square.on.square", action: model.appendPDF, disabled: model.document == nil)
            tool("Remove", icon: "trash", action: model.deleteSelectedPage, disabled: model.document == nil || model.pageCount <= 1)
            tool("Rotate", icon: "rotate.right", action: model.rotateSelectedPage, disabled: model.document == nil)
            tool("Export Images", icon: "photo", action: model.presentImageExport, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Text", icon: "textformat", action: model.addText, disabled: model.document == nil)
            tool("Add Image", icon: "photo.badge.plus", action: model.addImage, disabled: model.document == nil)
            tool("Edit Text", icon: "pencil", action: model.editSelectedText, disabled: model.document == nil)
            moveButton("arrow.left", dx: -4, dy: 0)
            moveButton("arrow.right", dx: 4, dy: 0)
            moveButton("arrow.up", dx: 0, dy: 4)
            moveButton("arrow.down", dx: 0, dy: -4)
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

    private func moveButton(_ icon: String, dx: CGFloat, dy: CGFloat) -> some View {
        Button { model.moveSelectedAnnotation(dx: dx, dy: dy) } label: { Image(systemName: icon) }
            .buttonStyle(.borderless).controlSize(.small)
            .disabled(model.document == nil)
            .help("Nudge selected annotation")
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
        view.onPageChange = { [weak model] page in
            guard let model, let document = model.document else { return }
            if let index = document.index(for: page) as Int?, index != NSNotFound { model.selectedPage = index }
        }
        model.pdfView = view
        view.document = model.document
        return view
    }

    func updateNSView(_ nsView: InteractivePDFView, context: Context) {
        if nsView.document !== model.document {
            nsView.document = model.document
        }
        nsView.needsDisplay = true
    }
}

final class InteractivePDFView: PDFView {
    var onAnnotationClick: ((PDFAnnotation?, PDFPage?) -> Void)?
    var onPageChange: ((PDFPage) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let page = page(for: point, nearest: false) {
            let pagePoint = convert(point, to: page)
            let annotation = page.annotations.reversed().first {
                $0.bounds.insetBy(dx: -3, dy: -3).contains(pagePoint)
            }
            onAnnotationClick?(annotation, page)
            onPageChange?(page)
        } else { onAnnotationClick?(nil, nil) }
        super.mouseDown(with: event)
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
