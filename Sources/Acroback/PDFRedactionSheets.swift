import SwiftUI

struct PDFRedactionSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    private var appliesRedactions: Bool { !model.pendingRedactions.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Redact & Sanitize", systemImage: "eye.slash.fill")
                .font(.title3.bold())
            Text("Marked regions are painted into the page pixels before a new PDF is built. Redaction is permanent in that copy; the source stays unchanged.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if model.pendingRedactions.isEmpty {
                Text("No redaction regions are marked. You can still create a sanitized copy to remove hidden PDF objects and metadata.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(model.pendingRedactions.count) region(s) marked")
                    .font(.headline)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.pendingRedactions) { region in
                            HStack {
                                Label("Page \(region.pageIndex + 1)", systemImage: "rectangle.fill")
                                Spacer()
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    model.removePendingRedaction(id: region.id)
                                }
                                .labelStyle(.iconOnly)
                                .help("Remove this redaction mark")
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .frame(maxHeight: 140)
            }
            Text("The new copy is rebuilt from lossless page images at 300 DPI. Text, links, comments, forms, attachments, and metadata won’t remain interactive or selectable in the sanitized copy.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Mark Area…") {
                    model.toggleRedactionSelection()
                    dismiss()
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button(appliesRedactions ? "Apply Redactions & Save Copy…" : "Save Sanitized Copy…") {
                    model.exportSanitizedCopy(applyingPendingRedactions: appliesRedactions)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540, height: appliesRedactions ? 430 : 330)
    }
}
