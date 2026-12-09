import AppKit
import AcrobackPDFiumBridge
import AcrobackTextCore
import PDFKit
import SwiftUI

@MainActor
extension EditorModel {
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

    func makeDraftFont() -> NSFont {
        let size = CGFloat(min(96, max(6, textFontSize)))
        let base = textFontFamily == "System"
            ? NSFont.systemFont(ofSize: size)
            : (NSFont(name: textFontFamily, size: size) ?? NSFont.systemFont(ofSize: size))
        var traits: NSFontTraitMask = []
        if textIsBold { traits.insert(.boldFontMask) }
        if textIsItalic { traits.insert(.italicFontMask) }
        return traits.isEmpty ? base : NSFontManager.shared.convert(base, toHaveTrait: traits)
    }

    func loadDraftStyle(font: NSFont?, color: NSColor?) {
        guard let font else { return }
        let family = font.familyName ?? "System"
        textFontFamily = fontFamilies.contains(family) ? family : "System"
        textFontSize = Double(font.pointSize)
        let traits = NSFontManager.shared.traits(of: font)
        textIsBold = traits.contains(.boldFontMask)
        textIsItalic = traits.contains(.italicFontMask)
        if let color { textColor = Color(nsColor: color) }
    }
}
