import AppKit
import PDFKit

final class AnnotationSelectionOverlayView: NSView {
    weak var canvas: InteractivePDFView?

    private var cursorTrackingArea: NSTrackingArea!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installCursorTrackingArea()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installCursorTrackingArea()
    }

    private func installCursorTrackingArea() {
        let area = NSTrackingArea(rect: .zero,
                                  options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        canvas?.resetSelectionCursorRects(in: self)
    }

    override func cursorUpdate(with event: NSEvent) {
        canvas?.setCanvasCursor()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let overlayPoint = convert(point, from: superview)
        return canvas?.redactionMarkID(at: overlayPoint, in: self) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let id = canvas?.redactionMarkID(at: point, in: self) else { return }
        canvas?.onRedactionMarkRemove?(id)
    }

    override func draw(_ dirtyRect: NSRect) {
        canvas?.drawSelectionOverlay(in: self)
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
