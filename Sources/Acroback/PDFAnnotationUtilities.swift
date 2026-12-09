import PDFKit

func isFreeTextAnnotation(_ annotation: PDFAnnotation) -> Bool {
    let subtype = PDFAnnotationSubtype.freeText.rawValue
    let typeName = subtype.hasPrefix("/") ? String(subtype.dropFirst()) : subtype
    return annotation.type == typeName
}

func isStickyNote(_ annotation: PDFAnnotation) -> Bool {
    let subtype = PDFAnnotationSubtype.text.rawValue
    let typeName = subtype.hasPrefix("/") ? String(subtype.dropFirst()) : subtype
    return annotation.type == typeName
}

func isFormWidget(_ annotation: PDFAnnotation) -> Bool {
    let subtype = PDFAnnotationSubtype.widget.rawValue
    let typeName = subtype.hasPrefix("/") ? String(subtype.dropFirst()) : subtype
    return annotation.type == typeName
}
