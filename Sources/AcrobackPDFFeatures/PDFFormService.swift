import AppKit
import Foundation
import PDFKit

public struct PDFFormField: Identifiable {
    public let pageIndex: Int
    public let annotation: PDFAnnotation

    public var id: ObjectIdentifier { ObjectIdentifier(annotation) }
    public var name: String { annotation.fieldName ?? "Unnamed field" }
}

/// Creates and enumerates standard PDF widget annotations supported by PDFKit.
public enum PDFFormService {
    public static func fields(in document: PDFDocument) -> [PDFFormField] {
        (0..<document.pageCount).flatMap { pageIndex -> [PDFFormField] in
            guard let page = document.page(at: pageIndex) else { return [] }
            return page.annotations
                .filter(isWidget)
                .map { PDFFormField(pageIndex: pageIndex, annotation: $0) }
        }
    }

    public static func isWidget(_ annotation: PDFAnnotation) -> Bool {
        let rawType = PDFAnnotationSubtype.widget.rawValue
        let type = rawType.hasPrefix("/") ? String(rawType.dropFirst()) : rawType
        return annotation.type == type
    }

    @discardableResult
    public static func addTextField(named name: String, bounds: CGRect, to page: PDFPage) -> PDFAnnotation {
        let field = PDFAnnotation(bounds: bounds, forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = name
        field.widgetStringValue = ""
        field.widgetDefaultStringValue = ""
        field.font = .systemFont(ofSize: 12)
        field.fontColor = .black
        field.backgroundColor = .white
        field.color = .darkGray
        field.isReadOnly = false
        let border = PDFBorder()
        border.lineWidth = 1
        field.border = border
        page.addAnnotation(field)
        return field
    }

    @discardableResult
    public static func addCheckBox(named name: String, bounds: CGRect, to page: PDFPage) -> PDFAnnotation {
        let field = PDFAnnotation(bounds: bounds, forType: .widget, withProperties: nil)
        field.widgetFieldType = .button
        field.widgetControlType = .checkBoxControl
        field.fieldName = name
        field.buttonWidgetStateString = "Yes"
        field.buttonWidgetState = PDFWidgetCellState(rawValue: 0)!
        field.backgroundColor = .white
        field.color = .darkGray
        field.isReadOnly = false
        let border = PDFBorder()
        border.lineWidth = 1
        field.border = border
        page.addAnnotation(field)
        return field
    }
}
