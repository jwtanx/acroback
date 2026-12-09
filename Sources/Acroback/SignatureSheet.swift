import SwiftUI

struct SignatureSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [SignatureStroke] = []
    @State private var signatureName = "My Signature"
    @State private var selectedSavedSignatureID: UUID?
    @State private var signaturePendingDeletion: SavedSignature?
    @State private var showingDeleteConfirmation = false

    private var selectedSavedSignature: SavedSignature? {
        model.savedSignatures.first { $0.id == selectedSavedSignatureID }
    }

    private var canPlaceSignature: Bool {
        !strokes.isEmpty || selectedSavedSignature != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "signature")
                    .font(.system(size: 24))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add Signature").font(.title3.bold())
                    Text("Draw a signature, save it on this Mac, and place it on page \(model.selectedPage + 1).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("Draw your signature").font(.headline)
                Spacer()
                Button("Clear") {
                    strokes.removeAll()
                    selectedSavedSignatureID = nil
                }
                .disabled(strokes.isEmpty)
            }

            SignaturePad(strokes: $strokes) {
                selectedSavedSignatureID = nil
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary, lineWidth: 1))

            HStack(spacing: 10) {
                TextField("Signature name", text: $signatureName)
                    .textFieldStyle(.roundedBorder)
                Button("Save for Later") {
                    if let saved = model.saveSignature(name: signatureName, strokes: strokes) {
                        selectedSavedSignatureID = saved.id
                    }
                }
                .disabled(strokes.isEmpty || signatureName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !model.savedSignatures.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Saved on this Mac").font(.headline)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(model.savedSignatures) { signature in
                                ZStack(alignment: .topTrailing) {
                                    Button {
                                        strokes.removeAll()
                                        signatureName = signature.name
                                        selectedSavedSignatureID = signature.id
                                    } label: {
                                        VStack(spacing: 4) {
                                            SignatureInk(strokes: signature.strokes)
                                                .frame(width: 116, height: 38)
                                            Text(signature.name)
                                                .font(.caption)
                                                .lineLimit(1)
                                        }
                                        .padding(8)
                                        .frame(width: 136, height: 66)
                                        .background(selectedSavedSignatureID == signature.id ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selectedSavedSignatureID == signature.id ? Color.accentColor : .clear, lineWidth: 1.5))
                                    }
                                    .buttonStyle(.plain)

                                    Button(role: .destructive) {
                                        signaturePendingDeletion = signature
                                        showingDeleteConfirmation = true
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 16, weight: .semibold))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.secondary)
                                            .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(signature.name)")
                                    .padding(4)
                                }
                                .contextMenu {
                                    Button("Remove Signature", systemImage: "trash", role: .destructive) {
                                        signaturePendingDeletion = signature
                                        showingDeleteConfirmation = true
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 72)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Place on PDF") {
                    let signatureStrokes = strokes.isEmpty ? (selectedSavedSignature?.strokes ?? []) : strokes
                    let name = selectedSavedSignature?.name ?? signatureName
                    if model.placeSignature(strokes: signatureStrokes, name: name) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canPlaceSignature)
            }
        }
        .padding(24)
        .frame(width: 560)
        .alert("Remove saved signature?", isPresented: $showingDeleteConfirmation, presenting: signaturePendingDeletion) { signature in
            Button("Remove", role: .destructive) {
                if model.removeSavedSignature(id: signature.id), selectedSavedSignatureID == signature.id {
                    selectedSavedSignatureID = nil
                }
                signaturePendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                signaturePendingDeletion = nil
            }
        } message: { signature in
            Text("\u{201C}\(signature.name)\u{201D} will be removed from this Mac.")
        }
    }
}

private struct SignaturePad: View {
    @Binding var strokes: [SignatureStroke]
    var onBeginDrawing: () -> Void
    @State private var currentPoints: [SignaturePoint] = []

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.white
                SignatureInk(strokes: strokes + (currentPoints.isEmpty ? [] : [SignatureStroke(points: currentPoints)]))
                if strokes.isEmpty && currentPoints.isEmpty {
                    Text("Draw with your mouse or trackpad")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = max(1, geometry.size.width)
                        let height = max(1, geometry.size.height)
                        let point = SignaturePoint(
                            x: min(1, max(0, value.location.x / width)),
                            y: min(1, max(0, value.location.y / height))
                        )
                        if currentPoints.isEmpty {
                            onBeginDrawing()
                            currentPoints = [point]
                        } else if let last = currentPoints.last {
                            let dx = point.x - last.x
                            let dy = point.y - last.y
                            if dx * dx + dy * dy > 0.00001 { currentPoints.append(point) }
                        }
                    }
                    .onEnded { _ in
                        if !currentPoints.isEmpty { strokes.append(SignatureStroke(points: currentPoints)) }
                        currentPoints.removeAll()
                    }
            )
        }
    }
}

private struct SignatureInk: View {
    let strokes: [SignatureStroke]

    var body: some View {
        Canvas { context, size in
            let lineWidth = max(2, size.height * 0.045)
            for stroke in strokes where !stroke.points.isEmpty {
                let points = stroke.points.map {
                    CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height)
                }
                if points.count == 1, let point = points.first {
                    let dot = CGRect(x: point.x - lineWidth / 2, y: point.y - lineWidth / 2, width: lineWidth, height: lineWidth)
                    context.fill(Path(ellipseIn: dot), with: .color(.black))
                } else {
                    var path = Path()
                    path.addLines(points)
                    context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}
