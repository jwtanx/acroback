import AppKit
import PDFKit

/// A text-markup annotation that PDFKit can save as a standard PDF annotation.
public enum PDFCommentMarkupKind: CaseIterable, Identifiable {
    case highlight
    case underline
    case strikethrough

    public var id: Self { self }

    public var title: String {
        switch self {
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        }
    }

    fileprivate var annotationType: PDFAnnotationSubtype {
        switch self {
        case .highlight: .highlight
        case .underline: .underline
        case .strikethrough: .strikeOut
        }
    }

    fileprivate var defaultColor: NSColor {
        switch self {
        case .highlight: NSColor.systemYellow.withAlphaComponent(0.4)
        case .underline: NSColor.systemBlue
        case .strikethrough: NSColor.systemRed
        }
    }
}

public struct PDFCommentMarkupItem {
    public let page: PDFPage
    public let annotation: PDFAnnotation
}

/// Creates PDFKit annotations for comments and text markup.
///
/// The caller owns document history, attaching the returned annotations to a
/// page, refreshing the PDF view, and saving the document.
public enum PDFCommentMarkupService {
    private static let noteSize = CGSize(width: 24, height: 24)

    /// Creates a standard sticky-note (`/Text`) annotation centered at a point
    /// in page space. Returns nil for blank text or a page with invalid bounds.
    public static func makeStickyNote(contents: String,
                                      on page: PDFPage,
                                      at point: CGPoint,
                                      color: NSColor = .systemYellow) -> PDFAnnotation? {
        let noteText = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !noteText.isEmpty else { return nil }

        let pageBounds = page.bounds(for: .cropBox).standardized
        guard pageBounds.width.isFinite, pageBounds.height.isFinite,
              pageBounds.width > 0, pageBounds.height > 0,
              point.x.isFinite, point.y.isFinite else {
            return nil
        }

        let size = CGSize(width: min(noteSize.width, pageBounds.width),
                          height: min(noteSize.height, pageBounds.height))
        let origin = CGPoint(
            x: min(max(point.x - size.width / 2, pageBounds.minX), pageBounds.maxX - size.width),
            y: min(max(point.y - size.height / 2, pageBounds.minY), pageBounds.maxY - size.height)
        )
        let annotation = PDFAnnotation(bounds: CGRect(origin: origin, size: size),
                                       forType: .text,
                                       withProperties: nil)
        annotation.contents = noteText
        annotation.color = color
        annotation.iconType = .note
        annotation.shouldPrint = true
        return annotation
    }

    /// Creates one standard PDF markup annotation for each selected text line.
    /// Selections spanning pages are split using each line's page-space bounds.
    /// A non-empty `comment` is stored in each annotation's contents field.
    public static func makeMarkups(for selection: PDFSelection,
                                   kind: PDFCommentMarkupKind,
                                   color: NSColor? = nil,
                                   comment: String? = nil) -> [PDFCommentMarkupItem] {
        guard let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return []
        }

        let note = comment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let annotationColor = color ?? kind.defaultColor
        var items: [PDFCommentMarkupItem] = []

        for lineSelection in selection.selectionsByLine() {
            for page in lineSelection.pages {
                let bounds = lineSelection.bounds(for: page).standardized
                guard bounds.minX.isFinite, bounds.minY.isFinite,
                      bounds.width.isFinite, bounds.height.isFinite,
                      bounds.width > 0, bounds.height > 0 else {
                    continue
                }

                let annotation = PDFAnnotation(bounds: bounds,
                                               forType: kind.annotationType,
                                               withProperties: nil)
                annotation.color = annotationColor
                if let note, !note.isEmpty {
                    annotation.contents = note
                }
                annotation.quadrilateralPoints = quadrilateralPoints(for: bounds)
                annotation.shouldPrint = true
                items.append(PDFCommentMarkupItem(page: page, annotation: annotation))
            }
        }

        return items
    }

    /// PDFKit markup quads use upper-left, upper-right, lower-left, lower-right
    /// order and absolute page-space coordinates.
    private static func quadrilateralPoints(for bounds: CGRect) -> [NSValue] {
        let upperLeft = CGPoint(x: bounds.minX, y: bounds.maxY)
        let upperRight = CGPoint(x: bounds.maxX, y: bounds.maxY)
        let lowerLeft = CGPoint(x: bounds.minX, y: bounds.minY)
        let lowerRight = CGPoint(x: bounds.maxX, y: bounds.minY)
        return [upperLeft, upperRight, lowerLeft, lowerRight].map(NSValue.init(point:))
    }
}
