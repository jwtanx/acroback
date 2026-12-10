import AppKit
import PDFKit

@MainActor
extension EditorModel {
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

    func removeSelectedObjectOrPage() {
        if selectedAnnotation != nil {
            deleteSelectedAnnotation()
        } else {
            deleteSelectedPage()
        }
    }
}
