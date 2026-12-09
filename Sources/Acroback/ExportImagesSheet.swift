import SwiftUI
import UniformTypeIdentifiers

struct ExportImagesSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var format: ImageExportFormat = .png
    @State private var dpiText = "144"
    @State private var jpegQuality = 0.9
    @State private var selectedPageOnly = false
    @State private var showingFolderPicker = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 24))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Export Pages as Images").font(.title3.bold())
                    Text("Choose a format, resolution, and destination.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Form {
                Picker("Format", selection: $format) {
                    ForEach(ImageExportFormat.allCases) { value in
                        Text(value.rawValue).tag(value)
                    }
                }

                HStack {
                    Text("Resolution")
                    Spacer()
                    TextField("144", text: $dpiText)
                        .frame(width: 78)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                    Text("DPI").foregroundStyle(.secondary)
                }

                if format == .jpeg {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("JPEG Quality")
                            Spacer()
                            Text("\(Int(jpegQuality * 100))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $jpegQuality, in: 0.4...1.0, step: 0.05)
                    }
                }

                Toggle("Export selected page only", isOn: $selectedPageOnly)
            }
            .formStyle(.grouped)

            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    model.activeSheet = nil
                    dismiss()
                }
                Button("Choose Folder…") {
                    guard let value = Int(dpiText), (36...600).contains(value) else {
                        errorMessage = "Enter a resolution from 36 to 600 DPI."
                        return
                    }
                    errorMessage = nil
                    showingFolderPicker = true
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 470, height: format == .jpeg ? 430 : 365)
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder):
                model.exportImages(
                    to: folder,
                    format: format,
                    dpi: Int(dpiText) ?? 144,
                    quality: jpegQuality,
                    selectedPageOnly: selectedPageOnly
                )
                model.activeSheet = nil
                dismiss()
            case .failure(let error):
                errorMessage = "Could not choose a folder: \(error.localizedDescription)"
            }
        }
    }
}
