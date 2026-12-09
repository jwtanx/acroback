import AppKit
import PDFKit

final class InteractivePDFView: PDFView {
    var onAnnotationClick: ((PDFAnnotation?, PDFPage?) -> Void)?
    var onAnnotationDoubleClick: ((PDFAnnotation, PDFPage) -> Void)?
    var onAnnotationDragBegan: (() -> Void)?
    var onAnnotationDragEnded: ((PDFAnnotation, PDFPage, Bool) -> Void)?
    var onPageChange: ((PDFPage) -> Void)?
    var onRegionSelected: ((PDFPage, CGRect) -> Void)?
    var regionSelectionMode: CanvasSelectionMode?
    var pendingRedactions: [PendingPDFRedaction] = []

    private weak var selectedAnnotation: PDFAnnotation?
    private weak var selectedPage: PDFPage?
    private lazy var selectionOverlay = AnnotationSelectionOverlayView()

    private enum ResizeHandle: CaseIterable {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left

        var movesMinX: Bool { self == .bottomLeft || self == .left || self == .topLeft }
        var movesMaxX: Bool { self == .bottomRight || self == .right || self == .topRight }
        var movesMinY: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
        var movesMaxY: Bool { self == .topLeft || self == .top || self == .topRight }
    }

    private enum DragOperation {
        case move
        case resize(ResizeHandle)
    }

    private struct AnnotationDrag {
        let annotation: PDFAnnotation
        let page: PDFPage
        let startPoint: CGPoint
        let startingBounds: CGRect
        let operation: DragOperation
        var didCheckpoint = false
        var didMove = false
    }

    private struct RegionSelectionDrag {
        let page: PDFPage
        let startPoint: CGPoint
        var currentPoint: CGPoint

        var bounds: CGRect {
            CGRect(x: startPoint.x, y: startPoint.y,
                   width: currentPoint.x - startPoint.x,
                   height: currentPoint.y - startPoint.y).standardized
        }
    }

    private var annotationDrag: AnnotationDrag?
    private var regionSelectionDrag: RegionSelectionDrag?
    private var selectionEventMonitor: Any?
    private weak var lastTextSelectionPage: PDFPage?
    private var lastTextSelectionBounds: CGRect?
    private var textSelectionDrag: (page: PDFPage, start: CGPoint, current: CGPoint)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, selectionEventMonitor == nil else { return }
        selectionEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.recordTextSelectionMouseEvent(event)
            return event
        }
    }

    deinit {
        if let selectionEventMonitor {
            NSEvent.removeMonitor(selectionEventMonitor)
        }
    }

    func textSelectionBounds(on page: PDFPage) -> CGRect? {
        guard lastTextSelectionPage === page else { return nil }
        return lastTextSelectionBounds
    }

    private func recordTextSelectionMouseEvent(_ event: NSEvent) {
        guard regionSelectionMode == nil else { return }
        guard let window else { return }
        if let eventWindow = event.window, eventWindow !== window { return }
        let viewPoint = convert(event.locationInWindow, from: nil)

        switch event.type {
        case .leftMouseDown:
            // The local monitor also sees clicks on the toolbar. Preserve the
            // last PDF drag selection when the user clicks Edit Text there.
            guard bounds.contains(viewPoint) else { return }
            textSelectionDrag = nil
            lastTextSelectionPage = nil
            lastTextSelectionBounds = nil
            if resizeHandle(at: viewPoint) != nil || annotationHit(at: viewPoint) != nil { return }
            guard let page = page(for: viewPoint, nearest: false) else { return }
            let pagePoint = convert(viewPoint, to: page)
            textSelectionDrag = (page, pagePoint, pagePoint)
        case .leftMouseDragged:
            guard let drag = textSelectionDrag,
                  let page = page(for: viewPoint, nearest: true),
                  page === drag.page else { return }
            textSelectionDrag = (drag.page, drag.start, convert(viewPoint, to: drag.page))
        case .leftMouseUp:
            guard let drag = textSelectionDrag else { return }
            textSelectionDrag = nil
            guard let page = page(for: viewPoint, nearest: true), page === drag.page else { return }
            let end = convert(viewPoint, to: drag.page)
            var selection = CGRect(x: drag.start.x, y: drag.start.y,
                                   width: end.x - drag.start.x, height: end.y - drag.start.y).standardized
            guard selection.width + selection.height > 3 else { return }
            if selection.width < 3 {
                selection = CGRect(x: selection.midX - 2, y: selection.minY,
                                   width: 4, height: selection.height)
            }
            if selection.height < 3 {
                selection = CGRect(x: selection.minX, y: selection.midY - 8,
                                   width: selection.width, height: 16)
            }
            lastTextSelectionPage = drag.page
            lastTextSelectionBounds = selection
        default:
            break
        }
    }

    func updateSelection(_ annotation: PDFAnnotation?, on page: PDFPage?) {
        selectedAnnotation = annotation
        selectedPage = annotation == nil ? nil : page
        if let page { annotationsChanged(on: page) }
        attachSelectionOverlay()
    }

    override func layout() {
        super.layout()
        attachSelectionOverlay()
    }

    private func attachSelectionOverlay() {
        guard let documentView else { return }
        // The document view scrolls with the page, so the selection chrome follows it.
        selectionOverlay.canvas = self
        selectionOverlay.autoresizingMask = [.width, .height]
        if selectionOverlay.superview !== documentView {
            selectionOverlay.removeFromSuperview()
            documentView.addSubview(selectionOverlay, positioned: .above, relativeTo: nil)
        }
        selectionOverlay.frame = documentView.bounds
        selectionOverlay.needsDisplay = true
    }

    private func invalidateSelectedPage() {
        needsDisplay = true
        selectionOverlay.needsDisplay = true
    }

    func drawSelectionOverlay(in overlay: NSView) {
        if let viewRect = selectionRectInView {
            let rect = overlay.convert(viewRect, from: self).insetBy(dx: -1, dy: -1)
            NSColor.systemBlue.withAlphaComponent(0.12).setFill()
            NSBezierPath(rect: rect).fill()
            NSColor.systemBlue.withAlphaComponent(0.92).setStroke()
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 1.25
            outline.stroke()

            for handle in ResizeHandle.allCases {
                let viewHandleRect = handleRect(for: handle, in: viewRect)
                let handleRect = overlay.convert(viewHandleRect, from: self)
                NSColor.white.withAlphaComponent(0.96).setFill()
                NSBezierPath(roundedRect: handleRect, xRadius: 2, yRadius: 2).fill()
                NSColor.systemBlue.setStroke()
                let border = NSBezierPath(roundedRect: handleRect, xRadius: 2, yRadius: 2)
                border.lineWidth = 1.25
                border.stroke()
            }
        }

        guard let document else { return }
        for redaction in pendingRedactions {
            guard let page = document.page(at: redaction.pageIndex) else { continue }
            drawRegion(redaction.bounds, on: page, in: overlay, color: .systemRed, alpha: 0.28)
        }
        if let regionSelectionDrag {
            let color: NSColor
            if regionSelectionMode == .redaction {
                color = .systemRed
            } else {
                color = .systemBlue
            }
            drawRegion(regionSelectionDrag.bounds, on: regionSelectionDrag.page, in: overlay, color: color, alpha: 0.28)
        }
    }

    private func drawRegion(_ bounds: CGRect, on page: PDFPage, in overlay: NSView,
                            color: NSColor, alpha: CGFloat) {
        let canvasRect = convert(bounds, from: page)
        let rect = overlay.convert(canvasRect, from: self)
        color.withAlphaComponent(alpha).setFill()
        NSBezierPath(rect: rect).fill()
        color.setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 1.5
        outline.stroke()
    }

    private var selectionRectInView: CGRect? {
        guard let selectedAnnotation, let selectedPage,
              selectedAnnotation.page === selectedPage else { return nil }
        return convert(selectedAnnotation.bounds, from: selectedPage)
    }

    private func handleRect(for handle: ResizeHandle, in rect: CGRect) -> CGRect {
        let center: CGPoint
        switch handle {
        case .bottomLeft: center = CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: center = CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: center = CGPoint(x: rect.maxX, y: rect.minY)
        case .right: center = CGPoint(x: rect.maxX, y: rect.midY)
        case .topRight: center = CGPoint(x: rect.maxX, y: rect.maxY)
        case .top: center = CGPoint(x: rect.midX, y: rect.maxY)
        case .topLeft: center = CGPoint(x: rect.minX, y: rect.maxY)
        case .left: center = CGPoint(x: rect.minX, y: rect.midY)
        }
        return CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
    }

    private func resizeHandle(at viewPoint: CGPoint) -> ResizeHandle? {
        guard let rect = selectionRectInView else { return nil }
        return ResizeHandle.allCases.first {
            handleRect(for: $0, in: rect).insetBy(dx: -3, dy: -3).contains(viewPoint)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // NSView.hitTest receives a point in the superview's coordinate space;
        // PDFView's page lookup expects its own view coordinates.
        let viewPoint = superview.map { convert(point, from: $0) } ?? point
        if regionSelectionMode != nil { return self }
        if resizeHandle(at: viewPoint) != nil || annotationHit(at: viewPoint) != nil {
            // PDFKit's page subviews otherwise receive these events first, which
            // lets FreeText's inline editor take over before we can start a drag.
            return self
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if regionSelectionMode != nil, let page = page(for: point, nearest: false) {
            let pagePoint = convert(point, to: page)
            regionSelectionDrag = RegionSelectionDrag(page: page, startPoint: pagePoint, currentPoint: pagePoint)
            annotationDrag = nil
            invalidateSelectedPage()
            return
        }
        if let annotation = selectedAnnotation, let page = selectedPage,
           let handle = resizeHandle(at: point) {
            onAnnotationClick?(annotation, page)
            annotationDrag = AnnotationDrag(
                annotation: annotation,
                page: page,
                startPoint: convert(point, to: page),
                startingBounds: annotation.bounds,
                operation: .resize(handle)
            )
            return
        }
        if let (page, annotation, pagePoint) = annotationHit(at: point) {
            onAnnotationClick?(annotation, page)
            onPageChange?(page)
            selectedAnnotation = annotation
            selectedPage = page
            invalidateSelectedPage()
            if event.clickCount >= 2, isFreeTextAnnotation(annotation) {
                onAnnotationDoubleClick?(annotation, page)
                annotationDrag = nil
                return
            }
            annotationDrag = AnnotationDrag(
                annotation: annotation,
                page: page,
                startPoint: pagePoint,
                startingBounds: annotation.bounds,
                operation: .move
            )
            return
        } else if let page = page(for: point, nearest: false) {
            onAnnotationClick?(nil, page)
            onPageChange?(page)
            selectedAnnotation = nil
            selectedPage = nil
            invalidateSelectedPage()
        } else {
            onAnnotationClick?(nil, nil)
            selectedAnnotation = nil
            selectedPage = nil
            invalidateSelectedPage()
        }
        annotationDrag = nil
        super.mouseDown(with: event)
    }

    private func annotationHit(at viewPoint: NSPoint) -> (PDFPage, PDFAnnotation, CGPoint)? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let pagePoint = convert(viewPoint, to: page)
        let directAnnotation = page.annotation(at: pagePoint).flatMap { isFormWidget($0) ? nil : $0 }
        guard let annotation = directAnnotation ?? page.annotations.reversed().first(where: {
            !isFormWidget($0) && $0.bounds.insetBy(dx: -3, dy: -3).contains(pagePoint)
        }) else { return nil }
        return (page, annotation, pagePoint)
    }

    override func mouseDragged(with event: NSEvent) {
        if var drag = regionSelectionDrag {
            let point = convert(event.locationInWindow, from: nil)
            guard let page = page(for: point, nearest: true), page === drag.page else { return }
            drag.currentPoint = convert(point, to: drag.page)
            regionSelectionDrag = drag
            invalidateSelectedPage()
            return
        }
        guard var drag = annotationDrag else {
            super.mouseDragged(with: event)
            return
        }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let pagePoint = convert(viewPoint, to: drag.page)
        let dx = pagePoint.x - drag.startPoint.x
        let dy = pagePoint.y - drag.startPoint.y
        guard abs(dx) > 0.2 || abs(dy) > 0.2 else { return }
        if !drag.didCheckpoint {
            onAnnotationDragBegan?()
            drag.didCheckpoint = true
        }
        switch drag.operation {
        case .move:
            drag.annotation.bounds = movedBounds(
                from: drag.startingBounds,
                by: CGPoint(x: dx, y: dy),
                pageBounds: drag.page.bounds(for: .mediaBox)
            )
        case .resize(let handle):
            drag.annotation.bounds = resizedBounds(
                from: drag.startingBounds,
                by: CGPoint(x: dx, y: dy),
                with: handle,
                annotation: drag.annotation,
                pageBounds: drag.page.bounds(for: .mediaBox)
            )
        }
        drag.didMove = true
        annotationDrag = drag
        annotationsChanged(on: drag.page)
        invalidateSelectedPage()
    }

    override func mouseUp(with event: NSEvent) {
        if let drag = regionSelectionDrag {
            regionSelectionDrag = nil
            invalidateSelectedPage()
            let clipped = drag.bounds.intersection(drag.page.bounds(for: .cropBox))
            if clipped.width >= 3, clipped.height >= 3 {
                onRegionSelected?(drag.page, clipped)
            }
            return
        }
        if let drag = annotationDrag {
            annotationDrag = nil
            if drag.didMove {
                onAnnotationDragEnded?(drag.annotation, drag.page, isResize(drag.operation))
            }
            return
        }
        super.mouseUp(with: event)
    }

    private func isResize(_ operation: DragOperation) -> Bool {
        if case .resize = operation { return true }
        return false
    }

    private func movedBounds(from startingBounds: CGRect, by delta: CGPoint, pageBounds: CGRect) -> CGRect {
        let proposed = startingBounds.offsetBy(dx: delta.x, dy: delta.y)
        let maxX = max(pageBounds.minX, pageBounds.maxX - proposed.width)
        let maxY = max(pageBounds.minY, pageBounds.maxY - proposed.height)
        return CGRect(
            x: min(max(proposed.minX, pageBounds.minX), maxX),
            y: min(max(proposed.minY, pageBounds.minY), maxY),
            width: proposed.width,
            height: proposed.height
        )
    }

    private func resizedBounds(from startingBounds: CGRect, by delta: CGPoint, with handle: ResizeHandle,
                               annotation: PDFAnnotation, pageBounds: CGRect) -> CGRect {
        var minX = startingBounds.minX
        var maxX = startingBounds.maxX
        var minY = startingBounds.minY
        var maxY = startingBounds.maxY
        let fontSize = annotation.font?.pointSize ?? 12
        let minimumWidth = max(24, fontSize * 2)
        let minimumHeight = max(20, fontSize * 1.3)

        if handle.movesMinX { minX = max(pageBounds.minX, min(minX + delta.x, maxX - minimumWidth)) }
        if handle.movesMaxX { maxX = min(pageBounds.maxX, max(maxX + delta.x, minX + minimumWidth)) }
        if handle.movesMinY { minY = max(pageBounds.minY, min(minY + delta.y, maxY - minimumHeight)) }
        if handle.movesMaxY { maxY = min(pageBounds.maxY, max(maxY + delta.y, minY + minimumHeight)) }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
