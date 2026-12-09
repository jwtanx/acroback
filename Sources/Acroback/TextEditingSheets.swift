import SwiftUI

struct TextAnnotationEditorSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.isEditingEmbeddedText ? "Edit PDF Text" : "Edit Text").font(.title3.bold())
            Text(model.isEditingEmbeddedText
                 ? "Replaces the selected PDF text in place. The original position, size, and color are kept; Helvetica is used if the embedded font lacks replacement characters."
                 : "Change the text and style here. Double-click the text to edit it; drag the outline to move or resize it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $model.textDraft)
                .font(.body)
                .frame(minHeight: 82)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary, lineWidth: 1))
            if model.needsManualEmbeddedTextEntry {
                Text("This PDF’s text map is unreadable. Type the replacement; Acroback will target the selected area.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !model.isEditingEmbeddedText {
                TextStyleControls(model: model)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Save Changes") {
                    if model.saveTextEdit() { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480, height: model.isEditingEmbeddedText ? 290 : 470)
    }
}

struct AddTextSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "textformat").font(.system(size: 23)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add Text").font(.title3.bold())
                    Text("Place text on page \(model.selectedPage + 1). Select it to edit, then drag the outline or handles to move and resize it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("Type your text", text: $model.textDraft)
                .textFieldStyle(.roundedBorder)
            TextStyleControls(model: model)
            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Add Text") {
                    model.placeTextAnnotation()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440, height: 390)
    }
}

struct TextStyleControls: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Picker("Font", selection: $model.textFontFamily) {
                    ForEach(model.fontFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 7) {
                    Text("Size")
                    TextField("16", value: $model.textFontSize, format: .number.precision(.fractionLength(0)))
                        .frame(width: 52)
                        .textFieldStyle(.roundedBorder)
                    Text("pt").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 16) {
                Toggle("Bold", isOn: $model.textIsBold).toggleStyle(.checkbox)
                Toggle("Italic", isOn: $model.textIsItalic).toggleStyle(.checkbox)
                ColorPicker("Color", selection: $model.textColor, supportsOpacity: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}
