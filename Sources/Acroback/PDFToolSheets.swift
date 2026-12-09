import AcrobackPDFFeatures
import SwiftUI

struct CommentSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.isEditingComment ? "Edit Comment" : "Add Comment").font(.title3.bold())
            Text("Comments are saved as standard PDF sticky notes and can be opened in other PDF readers.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $model.commentDraft)
                .font(.body)
                .frame(minHeight: 110)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary, lineWidth: 1))
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button(model.isEditingComment ? "Save Comment" : "Add Comment") {
                    model.saveComment()
                    if model.activeSheet == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480, height: 290)
    }
}

struct PDFComparisonSheet: View {
    let report: PDFComparisonReport?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PDF Comparison").font(.title3.bold())
            Text("This report compares selectable page text. It does not detect visual changes to images, layout, or annotation appearance.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let report {
                Text("\(report.changedPages.count) changed · \(report.addedPages.count) added · \(report.removedPages.count) removed")
                    .font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(report.pageDifferences) { difference in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pageDifferenceTitle(difference))
                                    .font(.subheadline.bold())
                                if !difference.textDifference.removedWords.isEmpty {
                                    Text("− " + difference.textDifference.removedWords.joined(separator: " "))
                                        .foregroundStyle(.red)
                                }
                                if !difference.textDifference.addedWords.isEmpty {
                                    Text("+ " + difference.textDifference.addedWords.joined(separator: " "))
                                        .foregroundStyle(.green)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                        if !report.hasChanges {
                            Text("No text differences found.").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520, height: 500)
    }

    private func pageDifferenceTitle(_ difference: PDFPageDifference) -> String {
        switch difference.kind {
        case .unchanged: "Page \(difference.originalPageNumber ?? 0) — unchanged"
        case .changed: "Page \(difference.originalPageNumber ?? 0) → Page \(difference.revisedPageNumber ?? 0) — changed"
        case .added: "Page \(difference.revisedPageNumber ?? 0) — added"
        case .removed: "Page \(difference.originalPageNumber ?? 0) — removed"
        }
    }
}

private enum CompressionPreset: String, CaseIterable, Identifiable {
    case preserveStructure = "Optimize images"
    case rasterize = "Rasterize all pages"

    var id: Self { self }
}

struct PDFCompressionSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset: CompressionPreset = .preserveStructure
    @State private var dpi = 150.0
    @State private var quality = 0.75

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Compress PDF").font(.title3.bold())
            Picker("Method", selection: $preset) {
                ForEach(CompressionPreset.allCases) { option in Text(option.rawValue).tag(option) }
            }
            .pickerStyle(.segmented)
            if preset == .preserveStructure {
                Text("PDFKit re-encodes and downsamples embedded images. Text, links, forms, and comments stay selectable. Image quality may decrease.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("This method turns each page into a JPEG image. Text, forms, links, and comments will no longer be separately selectable or interactive.")
                    .font(.callout).foregroundStyle(.orange)
                HStack {
                    Text("Resolution")
                    Slider(value: $dpi, in: 72...300, step: 12)
                    Text("\(Int(dpi)) DPI").monospacedDigit().frame(width: 62, alignment: .trailing)
                }
                HStack {
                    Text("JPEG quality")
                    Slider(value: $quality, in: 0.35...0.95, step: 0.05)
                    Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 62, alignment: .trailing)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save Compressed Copy…") {
                    let mode: AcrobackPDFConversion.CompressionMode = preset == .preserveStructure
                        ? .pdfKitImageOptimization
                        : .rasterized(dpi: dpi, jpegQuality: quality)
                    model.compressCurrentPDF(mode: mode)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520, height: preset == .preserveStructure ? 270 : 360)
    }
}

struct PDFSecuritySheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var userPassword = ""
    @State private var ownerPassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Password Protect PDF").font(.title3.bold())
            Text("Create a separate encrypted copy. The user password opens it; the owner password controls changes to security settings.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password to open the PDF", text: $userPassword)
                .textFieldStyle(.roundedBorder)
            SecureField("Owner password", text: $ownerPassword)
                .textFieldStyle(.roundedBorder)
            Text("Use two different passwords and store them safely. Acroback does not retain either password.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save Protected Copy…") {
                    model.protectCurrentPDF(userPassword: userPassword, ownerPassword: ownerPassword)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(userPassword.isEmpty || ownerPassword.isEmpty || userPassword == ownerPassword)
            }
        }
        .padding(24)
        .frame(width: 500, height: 300)
    }
}

struct OfficeConversionSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    private var inputIsPDF: Bool { model.officeInputURL?.pathExtension.lowercased() == "pdf" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Office Conversion").font(.title3.bold())
            if let result = model.officeConversionResult {
                Label("Converted \(result.outputURL.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(result.outputByteCount), countStyle: .file)) saved")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Conversion notes").font(.subheadline.bold())
                ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                    Text("• \(note)").font(.callout).foregroundStyle(.secondary)
                }
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else {
                Text(model.officeInputURL?.lastPathComponent ?? "No source selected")
                    .font(.callout.bold())
                    .lineLimit(1)
                Text("This feature requires LibreOffice installed on this Mac. Office-to-PDF layout can shift when fonts or Office-specific features differ.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if inputIsPDF {
                    Button("Convert to Word (.docx)") { model.runOfficeConversion(to: .docx) }
                    Button("Convert to Excel (.xlsx)") { model.runOfficeConversion(to: .xlsx) }
                    Button("Convert to PowerPoint (.pptx)") { model.runOfficeConversion(to: .pptx) }
                    Text("Word layout may need repair. Excel places extracted page text in one row per page. PowerPoint uses full-page images, which are not editable.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Convert Office document to PDF") { model.runOfficeConversion(to: .pdf) }
                    Text("Supported inputs: Word, Excel, and PowerPoint files, including their OpenDocument formats.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = model.officeConversionError {
                    Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                HStack { Spacer(); Button("Cancel") { dismiss() } }
            }
        }
        .padding(24)
        .frame(width: 500, height: model.officeConversionResult == nil ? 420 : 300)
    }
}
