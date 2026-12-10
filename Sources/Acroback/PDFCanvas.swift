import AppKit
import PDFKit
import SwiftUI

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
        view.onDeleteSelectedObject = { [weak model] in model?.deleteSelectedAnnotation() }
        view.onPageChange = { [weak model] page in
            guard let model, let document = model.document else { return }
            if let index = document.index(for: page) as Int?, index != NSNotFound { model.selectedPage = index }
        }
        view.onRegionSelected = { [weak model] page, bounds in
            model?.completeCanvasRegionSelection(on: page, bounds: bounds)
        }
        view.onRedactionMarkRemove = { [weak model] id in
            model?.removePendingRedaction(id: id)
        }
        view.regionSelectionMode = model.canvasSelectionMode
        view.rectangleDrawingColor = NSColor(model.rectangleBorderColor)
        view.rectangleDrawingFillColor = NSColor(model.rectangleFillColor)
        view.rectangleDrawingBorderWidth = CGFloat(model.rectangleBorderWidth)
        view.pendingRedactions = model.pendingRedactions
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
        nsView.regionSelectionMode = model.canvasSelectionMode
        nsView.rectangleDrawingColor = NSColor(model.rectangleBorderColor)
        nsView.rectangleDrawingFillColor = NSColor(model.rectangleFillColor)
        nsView.rectangleDrawingBorderWidth = CGFloat(model.rectangleBorderWidth)
        nsView.pendingRedactions = model.pendingRedactions
        nsView.needsDisplay = true
    }
}
