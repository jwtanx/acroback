import PDFKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if model.document == nil {
                welcome
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    PDFCanvas(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Text(model.status).lineLimit(1)
                Spacer()
                if model.document != nil { Text("\(model.selectedPage + 1) / \(model.pageCount)") }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .exportImages:
                ExportImagesSheet(model: model)
            case .addText:
                AddTextSheet(model: model)
            case .editText:
                TextAnnotationEditorSheet(model: model)
            case .signature:
                SignatureSheet(model: model)
            case .comment:
                CommentSheet(model: model)
            case .comparison:
                PDFComparisonSheet(report: model.comparisonReport)
            case .compression:
                PDFCompressionSheet(model: model)
            case .security:
                PDFSecuritySheet(model: model)
            case .officeConversion:
                OfficeConversionSheet(model: model)
            case .redaction:
                PDFRedactionSheet(model: model)
            case .forms:
                PDFFormsSheet(model: model)
            case .formFieldSetup:
                FormFieldSetupSheet(model: model)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            tool("Open", icon: "doc", action: model.openPDF)
            tool("Save", icon: "square.and.arrow.down", action: model.save, disabled: model.document == nil)
            tool("Save As", icon: "doc.on.doc", action: model.saveAs, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Pages", icon: "plus.square.on.square", action: model.appendPDF, disabled: model.document == nil)
            tool("Remove", icon: "trash", action: model.deleteSelectedPage, disabled: model.document == nil || model.pageCount <= 1)
            tool("Rotate", icon: "rotate.right", action: model.rotateSelectedPage, disabled: model.document == nil)
            tool("Export Images", icon: "photo", action: model.presentImageExport, disabled: model.document == nil)
            Divider().frame(height: 24)
            tool("Add Text", icon: "textformat", action: model.addText, disabled: model.document == nil)
            tool("Add Image", icon: "photo.badge.plus", action: model.addImage, disabled: model.document == nil)
            tool("Sign", icon: "signature", action: model.presentSignatureSheet, disabled: model.document == nil)
            tool("Edit Text", icon: "pencil", action: model.editSelectedText, disabled: model.document == nil)
            Menu {
                Button("Highlight Selection") { model.addMarkup(.highlight) }
                Button("Underline Selection") { model.addMarkup(.underline) }
                Button("Strikethrough Selection") { model.addMarkup(.strikethrough) }
                Divider()
                Button("Add Comment…", action: model.addComment)
                if let annotation = model.selectedAnnotation, isStickyNote(annotation) {
                    Button("Edit Selected Comment…", action: model.editSelectedComment)
                }
            } label: {
                Label("Comments", systemImage: "text.bubble")
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .disabled(model.document == nil)
            Menu {
                Button("Fill or Review Form Fields…", action: model.presentPDFForms)
                    .disabled(model.document == nil)
                Button("Add Form Field…", action: model.presentFormFieldSetup)
                    .disabled(model.document == nil)
            } label: {
                Label("Forms", systemImage: "checklist")
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .disabled(model.document == nil)
            Menu {
                Section("OCR") {
                    Button("Create Searchable PDF…", action: model.exportSearchablePDF)
                        .disabled(model.document == nil)
                    Button("Extract OCR Text…", action: model.exportOCRText)
                        .disabled(model.document == nil)
                }
                Section("Convert") {
                    Button("Export PDF as Text…", action: model.exportPDFAsText)
                        .disabled(model.document == nil)
                    Button("Export PDF as RTF…", action: model.exportPDFAsRTF)
                        .disabled(model.document == nil)
                    Button("Convert Images to PDF…", action: model.convertImagesToPDF)
                    Button("Convert Text or RTF to PDF…", action: model.convertTextOrRTFToPDF)
                    Button("Convert Office or PDF…", action: model.presentOfficeConversion)
                    Button("Export Pages as Images…", action: model.presentImageExport)
                        .disabled(model.document == nil)
                }
                Section("Compare and Compress") {
                    Button("Compare with Another PDF…", action: model.compareWithAnotherPDF)
                        .disabled(model.document == nil)
                    Button("Compress PDF…", action: model.presentCompression)
                        .disabled(model.document == nil)
                }
                Section("Security") {
                    Button(model.canvasSelectionMode == .redaction ? "Stop Marking Redactions" : "Mark Area for Redaction",
                           action: model.toggleRedactionSelection)
                        .disabled(model.document == nil)
                    Button("Redact or Sanitize PDF Copy…", action: model.presentRedactionReview)
                        .disabled(model.document == nil)
                    Divider()
                    Button("Password Protect PDF…") { model.activeSheet = .security }
                        .disabled(model.document == nil)
                    Button("Remove Document Metadata…", action: model.clearDocumentMetadata)
                        .disabled(model.document == nil)
                }
            } label: {
                Label("Tools", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            Spacer(minLength: 0)
            tool("Undo", icon: "arrow.uturn.backward", action: model.undo, disabled: !model.canUndo)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private func tool(_ title: String, icon: String, action: @escaping () -> Void, disabled: Bool = false) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(disabled)
        .help(title)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.richtext").font(.system(size: 52)).foregroundStyle(.blue)
            Text("Acroback").font(.largeTitle.bold())
            Text("A focused PDF workspace for macOS").foregroundStyle(.secondary)
            Button("Open a PDF…", action: model.openPDF).keyboardShortcut("o", modifiers: .command)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pages").font(.headline)
                Spacer()
                Button { model.moveSelectedPage(-1) } label: { Image(systemName: "arrow.up") }
                    .disabled(model.selectedPage <= 0).help("Move page up")
                Button { model.moveSelectedPage(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(model.selectedPage >= model.pageCount - 1).help("Move page down")
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 8) {
                    if let document = model.document {
                        ForEach(0..<document.pageCount, id: \.self) { index in
                            if let page = document.page(at: index) {
                                PageThumbnail(page: page, index: index + 1, selected: index == model.selectedPage)
                                    .id("\(model.revision)-\(index)")
                                    .onTapGesture { model.selectPage(index) }
                            }
                        }
                    }
                }
                .padding(10)
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Label("Edit history", systemImage: "clock.arrow.circlepath").font(.caption.bold())
                if model.history.isEmpty {
                    Text("Changes you make appear here.").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(model.history.prefix(4)) { item in
                        Text(item.title).font(.caption2).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(width: 190)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}
