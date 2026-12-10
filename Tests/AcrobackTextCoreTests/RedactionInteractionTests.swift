import AppKit
import PDFKit
import Testing
@testable import Acroback

@MainActor
@Suite
struct RedactionInteractionTests {
    @Test func removingLastMarkUpdatesRedactionStatus() {
        let model = EditorModel()
        let mark = PendingPDFRedaction(pageIndex: 0, bounds: CGRect(x: 20, y: 20, width: 30, height: 20))
        model.pendingRedactions = [mark]

        model.removePendingRedaction(id: mark.id)

        #expect(model.pendingRedactions.isEmpty)
        #expect(model.status == "Removed the last redaction mark")
    }

    @Test func redactionModeEnablesPlusCursorTracking() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 900),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let pdfView = InteractivePDFView(frame: window.contentView?.bounds ?? .zero)
        window.contentView = pdfView

        pdfView.regionSelectionMode = .redaction

        #expect(window.acceptsMouseMovedEvents)
        #expect(InteractivePDFView.redactionCrosshairCursor.image.size == NSSize(width: 18, height: 18))

        pdfView.regionSelectionMode = nil
        #expect(!window.acceptsMouseMovedEvents)
    }

    @Test func markedRegionRemoveHitRunsThroughPDFView() throws {
        let document = try #require(PDFDocument(data: makePDF()))
        let page = try #require(document.page(at: 0))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 900),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let pdfView = InteractivePDFView(frame: window.contentView?.bounds ?? .zero)
        window.contentView = pdfView
        pdfView.document = document
        pdfView.autoScales = false
        pdfView.scaleFactor = 1

        let mark = PendingPDFRedaction(
            pageIndex: 0,
            bounds: CGRect(x: 120, y: 180, width: 100, height: 36)
        )
        pdfView.pendingRedactions = [mark]
        pdfView.regionSelectionMode = .redaction
        pdfView.layoutSubtreeIfNeeded()

        let documentView = try #require(pdfView.documentView)
        let overlay = try #require(documentView.subviews.compactMap { $0 as? AnnotationSelectionOverlayView }.first)
        let canvasRect = pdfView.convert(mark.bounds, from: page)
        let overlayRect = overlay.convert(canvasRect, from: pdfView)
        let buttonCenter = CGPoint(x: overlayRect.maxX - 2, y: overlayRect.maxY + 2)
        let parentPoint = overlay.convert(buttonCenter, to: documentView)

        #expect(overlay.hitTest(parentPoint) === overlay)

        let windowPoint = overlay.convert(buttonCenter, to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 1,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        var removedID: UUID?
        pdfView.onRedactionMarkRemove = { removedID = $0 }

        #expect(pdfView.removeRedactionMark(at: event))
        #expect(removedID == mark.id)
        window.orderOut(nil)
    }

    private func makePDF() -> Data {
        let output = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &mediaBox, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(mediaBox)
        context.endPDFPage()
        context.closePDF()
        return output as Data
    }
}
