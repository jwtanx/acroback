import AppKit
import AcrobackPDFFeatures
import PDFKit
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
        pendingRedactions.removeAll { $0.id == id }
    }

    func presentPDFForms() {
        guard document != nil else { return }
        canvasSelectionMode = nil
        activeSheet = .forms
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
        case .redaction: "redaction area"
        case .textField: "text field"
        case .checkBox: "checkbox"
        }
    }
}
