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
    case redaction
    case forms
    case formFieldSetup

    var id: String { rawValue }
}

struct HistoryItem: Identifiable {
    let id = UUID()
    let title: String
    let time: Date
}

struct PendingPDFRedaction: Identifiable {
    let id = UUID()
    let pageIndex: Int
    let bounds: CGRect

    var serviceRegion: PDFRedactionRegion {
        PDFRedactionRegion(pageIndex: pageIndex, bounds: bounds)
    }
}

enum CanvasSelectionMode: Equatable {
    case redaction
    case rectangle
    case textField(name: String)
    case checkBox(name: String)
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
    @Published var pendingRedactions: [PendingPDFRedaction] = []
    @Published var canvasSelectionMode: CanvasSelectionMode?
    @Published var rectangleBorderColor = Color.blue
    @Published var rectangleFillColor = Color.blue.opacity(0.18)
    @Published var rectangleBorderWidth = 2.0

    var isShowingRedactionBanner: Bool {
        canvasSelectionMode == .redaction || !pendingRedactions.isEmpty
    }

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
