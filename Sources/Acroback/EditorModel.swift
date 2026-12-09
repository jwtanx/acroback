import AppKit
import AcrobackPDFFeatures
import PDFKit
import SwiftUI

enum EditorSheet: String, Identifiable {
    case exportImages
    case addText
    case editText
    case signature
    case comment
    case comparison
    case compression
    case security
    case officeConversion

    var id: String { rawValue }
}

struct HistoryItem: Identifiable {
    let id = UUID()
    let title: String
    let time: Date
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var document: PDFDocument?
    @Published var fileURL: URL?
    @Published var selectedPage = 0
    @Published var revision = 0
    @Published var status = "Open a PDF to begin"
    @Published var selectedAnnotation: PDFAnnotation?
    @Published var history: [HistoryItem] = []
    @Published var activeSheet: EditorSheet?
    @Published var textDraft = ""
    @Published var textFontFamily = "System"
    @Published var textFontSize = 16.0
    @Published var textIsBold = false
    @Published var textIsItalic = false
    @Published var textColor = Color.black
    @Published var commentDraft = ""
    @Published var comparisonReport: PDFComparisonReport?
    @Published var officeInputURL: URL?
    @Published var officeConversionResult: LibreOfficeConversionService.Result?
    @Published var officeConversionError: String?
    @Published var savedSignatures: [SavedSignature] = []

    let fontFamilies = ["System", "Helvetica Neue", "Avenir Next", "Georgia", "Times New Roman", "Courier New"]

    struct Snapshot {
        let data: Data
        let description: String
        let selectedPage: Int
    }
    var snapshots: [Snapshot] = []
    var sourcePDFData: Data?
    var hasAppChangesSinceSource = false
    var annotationBeingEdited: PDFAnnotation?
    var commentBeingEdited: PDFAnnotation?
    var selectedAnnotationPageIndex: Int?
    var embeddedTextBeingEdited: String?
    var embeddedTextSelectionBounds: CGRect?
    var embeddedTextOverlayBounds: CGRect?
    var embeddedTextNeedsOverlayReplacement = false
    var embeddedTextPageIndex: Int?
    weak var pdfView: InteractivePDFView?

    init() {
        loadSavedSignatures()
    }
}
