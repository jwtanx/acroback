import AppKit
import PDFKit

@MainActor
extension EditorModel {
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
        pendingRedactions.removeAll()
        canvasSelectionMode = nil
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
}
