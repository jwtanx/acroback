import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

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

    private struct Snapshot {
        let data: Data
        let description: String
    }
    private var snapshots: [Snapshot] = []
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
        revision += 1
        if !history.isEmpty { history.removeFirst() }
        status = "Restored before: \(last.description)"
    }

    func selectPage(_ index: Int) {
        guard let document, index >= 0, index < document.pageCount, let page = document.page(at: index) else { return }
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
        annotation.fontColor = .labelColor
        annotation.color = .clear
        annotation.border = PDFBorder()
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        revision += 1
        status = "Added text annotation · drag it to reposition"
    }

    func editSelectedText() {
        guard let annotation = selectedAnnotation else {
            status = "Click a text annotation in the page first."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Edit annotation text"
        let field = NSTextField(string: annotation.contents ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 26)
        alert.accessoryView = field
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        checkpoint("Edited text annotation")
        annotation.removeValue(forAnnotationKey: .appearanceDictionary)
        annotation.contents = field.stringValue
        revision += 1
        status = "Updated text annotation"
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
              let page = document?.page(at: selectedPage) else { return }
        checkpoint("Removed annotation")
        page.removeAnnotation(annotation)
        selectedAnnotation = nil
        revision += 1
        status = "Removed annotation"
    }

    func exportImages() {
        guard let document, document.pageCount > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "Export pages as images"
        let format = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
        format.addItems(withTitles: ["PNG", "JPEG", "TIFF"])
        let dpi = NSTextField(string: "144")
        dpi.frame = NSRect(x: 0, y: 0, width: 75, height: 24)
        let quality = NSSlider(value: 0.9, minValue: 0.1, maxValue: 1.0, target: nil, action: nil)
        quality.frame = NSRect(x: 0, y: 0, width: 210, height: 24)
        let exportSelected = NSButton(checkboxWithTitle: "Export selected page only", target: nil, action: nil)
        let stack = NSStackView(views: [format, label("Resolution (DPI)"), dpi, label("JPEG quality"), quality, exportSelected])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        alert.accessoryView = stack
        alert.addButton(withTitle: "Choose Folder…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let folderPanel = NSOpenPanel()
        folderPanel.canChooseFiles = false
        folderPanel.canChooseDirectories = true
        folderPanel.prompt = "Export Here"
        guard folderPanel.runModal() == .OK, let folder = folderPanel.url else { return }
        let dpiValue = max(36, min(600, dpi.integerValue))
        let scale = CGFloat(dpiValue) / 72
        let type: NSBitmapImageRep.FileType = [.png, .jpeg, .tiff][format.indexOfSelectedItem]
        let suffix = ["png", "jpg", "tiff"][format.indexOfSelectedItem]
        let indices: [Int] = exportSelected.state == .on ? [selectedPage] : Array(0..<document.pageCount)
        do {
            for index in indices {
                guard let page = document.page(at: index) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let size = NSSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = size
                NSGraphicsContext.saveGraphicsState()
                let graphicsContext = NSGraphicsContext(bitmapImageRep: rep)
                NSGraphicsContext.current = graphicsContext
                graphicsContext?.imageInterpolation = .high
                if let context = graphicsContext?.cgContext {
                    context.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: context)
                }
                NSGraphicsContext.restoreGraphicsState()
                let properties: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: quality.doubleValue]
                guard let data = rep.representation(using: type, properties: properties) else { continue }
                let output = folder.appendingPathComponent(String(format: "page-%03d.%@", index + 1, suffix))
                try data.write(to: output, options: .atomic)
            }
            status = "Exported \(indices.count) page image(s) to \(folder.lastPathComponent)"
        } catch { status = "Image export failed: \(error.localizedDescription)" }
    }

    private func label(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        return label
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
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            tool("Open", icon: "doc", action: model.openPDF)
            tool("Save", icon: "square.and.arrow.down", action: model.save, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Pages", icon: "plus.square.on.square", action: model.appendPDF, disabled: model.document == nil)
            tool("Remove", icon: "trash", action: model.deleteSelectedPage, disabled: model.document == nil || model.pageCount <= 1)
            tool("Rotate", icon: "rotate.right", action: model.rotateSelectedPage, disabled: model.document == nil)
            tool("Export Images", icon: "photo", action: model.exportImages, disabled: model.document == nil)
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
        view.onAnnotationClick = { [weak model] annotation in model?.selectedAnnotation = annotation }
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
    var onAnnotationClick: ((PDFAnnotation?) -> Void)?
    var onPageChange: ((PDFPage) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let page = page(for: point, nearest: false) {
            let pagePoint = convert(point, to: page)
            onAnnotationClick?(page.annotation(at: pagePoint))
            onPageChange?(page)
        } else { onAnnotationClick?(nil) }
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
