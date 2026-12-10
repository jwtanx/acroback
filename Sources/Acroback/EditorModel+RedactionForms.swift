import AppKit
import AcrobackPDFFeatures
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
extension EditorModel {
    func toggleRedactionSelection() {
        guard document != nil else { return }
        if canvasSelectionMode == .redaction {
            canvasSelectionMode = nil
            status = pendingRedactions.isEmpty
                ? "Stopped marking redactions"
                : "Stopped marking · \(pendingRedactions.count) redaction region(s) ready to review"
        } else {
            canvasSelectionMode = .redaction
            activeSheet = nil
            status = "Drag over each area to redact · select Apply Redactions when finished"
        }
    }

    func presentRedactionReview() {
        guard document != nil else { return }
        canvasSelectionMode = nil
        activeSheet = .redaction
    }

    func removePendingRedaction(id: UUID) {
        let previousCount = pendingRedactions.count
        pendingRedactions.removeAll { $0.id == id }
        guard pendingRedactions.count != previousCount else { return }
        status = pendingRedactions.isEmpty
            ? "Removed the last redaction mark"
            : "Removed a redaction mark · \(pendingRedactions.count) remain"
    }

    func cancelRedactionWorkflow() {
        canvasSelectionMode = nil
        pendingRedactions.removeAll()
        status = "Redaction marking canceled"
    }

    func presentPDFForms() {
        guard document != nil else { return }
        canvasSelectionMode = nil
        activeSheet = .forms
    }

    func startRectanglePlacement() {
        guard document != nil else { return }
        canvasSelectionMode = .rectangle
        activeSheet = nil
        status = "Drag across the page to draw a rectangle · adjust its style from the toolbar"
    }

    func pickRectangleColor() {
        guard document != nil else { return }
        NSColorSampler().show { [weak self] sampledColor in
            guard let self, let sampledColor else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.rectangleBorderColor = Color(nsColor: sampledColor)
                self.status = "Rectangle border color sampled from the screen"
            }
        }
    }

    func presentFormFieldSetup() {
        guard document != nil else { return }
        activeSheet = .formFieldSetup
    }

    func startFormFieldPlacement(kind: CanvasSelectionMode, name: String) {
        let baseName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseName.isEmpty else {
            status = "Enter a name for the form field."
            return
        }
        if case .redaction = kind { return }
        startPlacement(kind: kind, baseName: baseName)
    }

    private func startPlacement(kind: CanvasSelectionMode, baseName: String) {
        let existingNames = Set(document.map { PDFFormService.fields(in: $0).map(\.name) } ?? [])
        var uniqueName = baseName
        var suffix = 2
        while existingNames.contains(uniqueName) {
            uniqueName = "\(baseName) \(suffix)"
            suffix += 1
        }
        switch kind {
        case .rectangle:
            return
        case .textField:
            canvasSelectionMode = .textField(name: uniqueName)
        case .checkBox:
            canvasSelectionMode = .checkBox(name: uniqueName)
        case .redaction:
            return
        }
        activeSheet = nil
        status = "Drag across the page to place the \(kindLabel(kind))"
    }

    func completeCanvasRegionSelection(on page: PDFPage, bounds: CGRect) {
        guard let document else { return }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return }
        let pageBounds = page.bounds(for: .cropBox)
        let selection = bounds.standardized.intersection(pageBounds)
        guard !selection.isNull, !selection.isEmpty else { return }

        switch canvasSelectionMode {
        case .redaction:
            pendingRedactions.append(PendingPDFRedaction(pageIndex: pageIndex, bounds: selection))
            status = "Marked page \(pageIndex + 1) · \(pendingRedactions.count) redaction region(s)"
        case .rectangle:
            guard selection.width >= 4, selection.height >= 4 else {
                status = "Make the rectangle at least 4 by 4 points. Drag again to draw it."
                return
            }
            checkpoint("Drew rectangle")
            let annotation = PDFAnnotation(bounds: selection, forType: .square, withProperties: nil)
            annotation.color = NSColor(rectangleBorderColor).usingColorSpace(.deviceRGB) ?? .systemBlue
            annotation.interiorColor = NSColor(rectangleFillColor).usingColorSpace(.deviceRGB) ?? .clear
            let border = PDFBorder()
            border.lineWidth = CGFloat(rectangleBorderWidth)
            annotation.border = border
            page.addAnnotation(annotation)
            selectedAnnotation = annotation
            selectedAnnotationPageIndex = pageIndex
            canvasSelectionMode = nil
            revision += 1
            status = "Drew rectangle · drag its handles to resize"
        case .textField(let name):
            guard selection.width >= 32, selection.height >= 18 else {
                status = "Make the text field area at least 32 by 18 points. Drag again to place it."
                return
            }
            checkpoint("Added PDF text field")
            PDFFormService.addTextField(named: name, bounds: selection, to: page)
            canvasSelectionMode = nil
            revision += 1
            status = "Added form field \(name) · click it on the page to enter a value"
        case .checkBox(let name):
            guard selection.width >= 16, selection.height >= 16 else {
                status = "Make the checkbox area at least 16 by 16 points. Drag again to place it."
                return
            }
            let side = min(30, min(selection.width, selection.height))
            let checkbox = CGRect(x: selection.midX - side / 2, y: selection.midY - side / 2,
                                  width: side, height: side)
            checkpoint("Added PDF checkbox")
            PDFFormService.addCheckBox(named: name, bounds: checkbox, to: page)
            canvasSelectionMode = nil
            revision += 1
            status = "Added checkbox \(name) · click it on the page to toggle it"
        case nil:
            break
        }
    }

    func exportSanitizedCopy(applyingPendingRedactions: Bool) {
        guard let document, let sourceData = document.dataRepresentation() else { return }
        if applyingPendingRedactions && pendingRedactions.isEmpty {
            status = "Mark at least one region before applying redactions."
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let suffix = applyingPendingRedactions ? " redacted sanitized.pdf" : " sanitized.pdf"
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + suffix
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }
        if fileURL?.standardizedFileURL == outputURL.standardizedFileURL {
            status = "Save the sanitized copy to a different file so the source remains intact."
            return
        }

        let regions = applyingPendingRedactions ? pendingRedactions.map(\.serviceRegion) : []
        status = applyingPendingRedactions ? "Applying redactions and sanitizing pages…" : "Sanitizing pages…"
        do {
            let output = try PDFRedactionService.makeSanitizedCopy(from: sourceData, redactions: regions)
            try output.write(to: outputURL, options: .atomic)
            if applyingPendingRedactions { pendingRedactions.removeAll() }
            status = applyingPendingRedactions
                ? "Applied \(regions.count) redaction(s) · saved sanitized copy \(outputURL.lastPathComponent)"
                : "Saved sanitized copy · \(outputURL.lastPathComponent)"
            activeSheet = nil
        } catch {
            status = "Could not create sanitized copy: \(error.localizedDescription)"
        }
    }

    private func kindLabel(_ kind: CanvasSelectionMode) -> String {
        switch kind {
        case .rectangle: "rectangle"
        case .redaction: "redaction area"
        case .textField: "text field"
        case .checkBox: "checkbox"
        }
    }
}
