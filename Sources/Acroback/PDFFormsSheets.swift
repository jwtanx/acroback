import AcrobackPDFFeatures
import PDFKit
import SwiftUI

struct PDFFormsSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    private var fields: [PDFFormField] {
        guard let document = model.document else { return [] }
        return PDFFormService.fields(in: document)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PDF Forms").font(.title3.bold())
            Text("Click an existing field directly on the page to fill it. New fields are standard PDF widgets and remain editable in compatible PDF readers.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if fields.isEmpty {
                ContentUnavailableView("No form fields found", systemImage: "rectangle.and.pencil.and.ellipsis",
                                       description: Text("Add a text field or checkbox to the current page."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(fields) { field in
                    HStack(spacing: 10) {
                        Image(systemName: icon(for: field.annotation))
                            .foregroundStyle(.tint)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(field.name).font(.body.weight(.medium))
                            Text("\(typeName(for: field.annotation)) · Page \(field.pageIndex + 1)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if field.annotation.widgetFieldType == .text {
                            Text(field.annotation.widgetStringValue?.isEmpty == false ? "Filled" : "Empty")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                Button("Add Field…") { model.presentFormFieldSetup() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520, height: 420)
    }

    private func typeName(for annotation: PDFAnnotation) -> String {
        if annotation.widgetFieldType == .text { return "Text field" }
        if annotation.widgetFieldType == .button,
           annotation.widgetControlType == .checkBoxControl { return "Checkbox" }
        if annotation.widgetFieldType == .choice { return "Choice field" }
        return "Form field"
    }

    private func icon(for annotation: PDFAnnotation) -> String {
        annotation.widgetFieldType == .button ? "checkmark.square" : "text.cursor"
    }
}

private enum NewFormFieldKind: String, CaseIterable, Identifiable {
    case text = "Text field"
    case checkBox = "Checkbox"

    var id: Self { self }
}

struct FormFieldSetupSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: NewFormFieldKind = .text

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add PDF Form Field").font(.title3.bold())
            Text("Choose a field type and name. Then drag on the current page to set its position and size.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Field type", selection: $kind) {
                ForEach(NewFormFieldKind.allCases) { value in Text(value.rawValue).tag(value) }
            }
            .pickerStyle(.segmented)
            TextField("Field name", text: $name)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Place Field") {
                    let mode: CanvasSelectionMode = kind == .text
                        ? .textField(name: name)
                        : .checkBox(name: name)
                    model.startFormFieldPlacement(kind: mode, name: name)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440, height: 280)
    }
}
