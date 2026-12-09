import AppKit
import AcrobackPDFFeatures
import PDFKit
import SwiftUI

@MainActor
extension EditorModel {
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
}
