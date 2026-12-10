import SwiftUI

struct RedactionStatusBanner: View {
    @ObservedObject var model: EditorModel

    private var isMarking: Bool { model.canvasSelectionMode == .redaction }

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(isMarking ? "Redaction mode is active" : "Redaction areas are marked")
                    .font(.callout.weight(.semibold))
                Text("\(model.pendingRedactions.count) marked · Drag to add more; use × on a rectangle to remove it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(isMarking ? "Stop" : "Mark more") {
                model.toggleRedactionSelection()
            }
            .buttonStyle(.borderless)
            Button("Redact") {
                model.presentRedactionReview()
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(model.pendingRedactions.isEmpty)
            Button {
                model.cancelRedactionWorkflow()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel redaction and remove all marks")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 680)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(.red.opacity(0.55), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Redaction controls")
    }
}
