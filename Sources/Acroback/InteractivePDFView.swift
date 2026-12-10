import AppKit
import PDFKit

final class InteractivePDFView: PDFView {
    static let selectionCrosshairCursor: NSCursor = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        image.lockFocus()

        func makeCrosshairPath(lineWidth: CGFloat) -> NSBezierPath {
            let center: CGFloat = 9
            let gap: CGFloat = 1.5
            let edge: CGFloat = 1
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .square
            path.move(to: CGPoint(x: edge, y: center))
            path.line(to: CGPoint(x: center - gap, y: center))
            path.move(to: CGPoint(x: center + gap, y: center))
            path.line(to: CGPoint(x: size.width - edge, y: center))
            path.move(to: CGPoint(x: center, y: edge))
            path.line(to: CGPoint(x: center, y: center - gap))
            path.move(to: CGPoint(x: center, y: center + gap))
            path.line(to: CGPoint(x: center, y: size.height - edge))
            return path
        }

        NSColor.black.setStroke()
        makeCrosshairPath(lineWidth: 3).stroke()
        NSColor.white.setStroke()
        makeCrosshairPath(lineWidth: 1).stroke()
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
    }()

    var onAnnotationClick: ((PDFAnnotation?, PDFPage?) -> Void)?
    var onAnnotationDoubleClick: ((PDFAnnotation, PDFPage) -> Void)?
    var onAnnotationDragBegan: (() -> Void)?
    var onAnnotationDragEnded: ((PDFAnnotation, PDFPage, Bool) -> Void)?
    var onDeleteSelectedObject: (() -> Void)?
    var onPageChange: ((PDFPage) -> Void)?
    var onRegionSelected: ((PDFPage, CGRect) -> Void)?
    var onRedactionMarkRemove: ((UUID) -> Void)?
    var rectangleDrawingColor: NSColor = .systemBlue
    var rectangleDrawingFillColor = NSColor.systemBlue.withAlphaComponent(0.18)
    var rectangleDrawingBorderWidth: CGFloat = 2
    var regionSelectionMode: CanvasSelectionMode? {
        didSet {
            guard oldValue != regionSelectionMode else { return }
            window?.invalidateCursorRects(for: self)
            window?.invalidateCursorRects(for: selectionOverlay)
            setCanvasCursorIfPointerIsInside()
            invalidateSelectedPage()
        }
    }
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
    private var cursorTrackingArea: NSTrackingArea?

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

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard selectedAnnotation != nil, (event.keyCode == 51 || event.keyCode == 117) else {
            super.keyDown(with: event)
            return
        }
        onDeleteSelectedObject?()
        updateSelection(nil, on: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
        setCanvasCursorIfPointerIsInside()
        guard window != nil, selectionEventMonitor == nil else { return }
        selectionEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if self.removeRedactionMark(at: event) {
                return nil
            }
            return event
        }
    }

    func setCanvasCursor() {
        (regionSelectionMode == nil ? NSCursor.arrow : Self.selectionCrosshairCursor).set()
    }

    private func setCanvasCursorIfPointerIsInside() {
        guard let window else { return }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(pointer) { setCanvasCursor() }
    }

    override func cursorUpdate(with event: NSEvent) {
        setCanvasCursor()
    }

    deinit {
        if let selectionEventMonitor {
            NSEvent.removeMonitor(selectionEventMonitor)
        }
    }

    func textSelectionBounds(on page: PDFPage) -> CGRect? {
        guard let selection = currentSelection,
              selection.pages.contains(where: { $0 === page }) else { return nil }
        let bounds = selection.bounds(for: page).standardized
        return bounds.isNull || bounds.isEmpty ? nil : bounds
    }

    func removeRedactionMark(at event: NSEvent) -> Bool {
        guard !pendingRedactions.isEmpty,
              let window,
              let contentView = window.contentView else { return false }

        let parentPoint = contentView.superview?.convert(event.locationInWindow, from: nil)
            ?? contentView.convert(event.locationInWindow, from: nil)
        guard let targetView = contentView.hitTest(parentPoint),
              targetView === self || targetView.isDescendant(of: self) else { return false }

        let overlayPoint = selectionOverlay.convert(event.locationInWindow, from: nil)
        guard let id = redactionMarkID(at: overlayPoint, in: selectionOverlay) else { return false }
        onRedactionMarkRemove?(id)
        return true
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

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: regionSelectionMode == nil ? .arrow : Self.selectionCrosshairCursor)
    }

    func resetSelectionCursorRects(in overlay: NSView) {
        overlay.addCursorRect(overlay.bounds, cursor: regionSelectionMode == nil ? .arrow : Self.selectionCrosshairCursor)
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
            let rect = drawRegion(redaction.bounds, on: page, in: overlay, color: .systemRed, alpha: 0.28)
            drawRedactionRemoveButton(for: rect)
        }
        if let regionSelectionDrag {
            if regionSelectionMode == .rectangle {
                let canvasRect = convert(regionSelectionDrag.bounds, from: regionSelectionDrag.page)
                let rect = overlay.convert(canvasRect, from: self)
                rectangleDrawingFillColor.setFill()
                NSBezierPath(rect: rect).fill()
                rectangleDrawingColor.setStroke()
                let border = NSBezierPath(rect: rect)
                border.lineWidth = max(0.5, rectangleDrawingBorderWidth)
                border.stroke()
            } else {
                let color: NSColor = regionSelectionMode == .redaction ? .systemRed : .systemBlue
                _ = drawRegion(regionSelectionDrag.bounds, on: regionSelectionDrag.page, in: overlay,
                               color: color, alpha: 0.28)
            }
        }
    }

    private func drawRegion(_ bounds: CGRect, on page: PDFPage, in overlay: NSView,
                            color: NSColor, alpha: CGFloat) -> CGRect {
        let canvasRect = convert(bounds, from: page)
        let rect = overlay.convert(canvasRect, from: self)
        color.withAlphaComponent(alpha).setFill()
        NSBezierPath(rect: rect).fill()
        color.setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 1.5
        outline.stroke()
        return rect
    }

    private func redactionRemoveButtonRect(for rect: CGRect) -> CGRect {
        let diameter: CGFloat = 12
        return CGRect(x: rect.maxX - diameter * 0.7, y: rect.maxY - diameter * 0.3,
                      width: diameter, height: diameter)
    }

    private func redactionRemoveButtonHitRect(for rect: CGRect) -> CGRect {
        let diameter: CGFloat = 18
        let center = CGPoint(x: rect.maxX - 2, y: rect.maxY + 2)
        return CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                      width: diameter, height: diameter)
    }

    private func drawRedactionRemoveButton(for rect: CGRect) {
        let buttonRect = redactionRemoveButtonRect(for: rect)
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: buttonRect).fill()
        NSColor.white.setStroke()
        let cross = NSBezierPath()
        cross.lineWidth = 1.25
        cross.lineCapStyle = .round
        cross.move(to: CGPoint(x: buttonRect.minX + 3.5, y: buttonRect.minY + 3.5))
        cross.line(to: CGPoint(x: buttonRect.maxX - 3.5, y: buttonRect.maxY - 3.5))
        cross.move(to: CGPoint(x: buttonRect.minX + 3.5, y: buttonRect.maxY - 3.5))
        cross.line(to: CGPoint(x: buttonRect.maxX - 3.5, y: buttonRect.minY + 3.5))
        cross.stroke()
    }

    func redactionMarkID(at point: NSPoint, in overlay: NSView) -> UUID? {
        guard let document else { return nil }
        for mark in pendingRedactions.reversed() {
            guard let page = document.page(at: mark.pageIndex) else { continue }
            let canvasRect = convert(mark.bounds, from: page)
            let overlayRect = overlay.convert(canvasRect, from: self)
            if redactionRemoveButtonHitRect(for: overlayRect).contains(point) {
                return mark.id
            }
        }
        return nil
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
            window?.makeFirstResponder(self)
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
            window?.makeFirstResponder(self)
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
        let directAnnotation = page.annotation(at: pagePoint).flatMap { isInteractiveAnnotation($0) ? $0 : nil }
        guard let annotation = directAnnotation ?? page.annotations.reversed().first(where: {
            isInteractiveAnnotation($0) && $0.bounds.insetBy(dx: -3, dy: -3).contains(pagePoint)
        }) else { return nil }
        return (page, annotation, pagePoint)
    }

    private func isInteractiveAnnotation(_ annotation: PDFAnnotation) -> Bool {
        isFreeTextAnnotation(annotation) || isStickyNote(annotation) || annotation is ImagePDFAnnotation
            || annotation.type == PDFAnnotationSubtype.square.rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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
