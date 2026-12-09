import AppKit
import PDFKit

@MainActor
extension EditorModel {
private var signatureLibraryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Acroback", isDirectory: true)
            .appendingPathComponent("signatures.json")
    }

    func loadSavedSignatures() {
        guard let url = signatureLibraryURL,
              let data = try? Data(contentsOf: url),
              let signatures = try? JSONDecoder().decode([SavedSignature].self, from: data) else { return }
        savedSignatures = signatures
    }

    @discardableResult
    func saveSignature(name: String, strokes: [SignatureStroke]) -> SavedSignature? {
        let signatureName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !signatureName.isEmpty, strokes.contains(where: { !$0.points.isEmpty }),
              let url = signatureLibraryURL else {
            status = "Draw a signature and give it a name before saving."
            return nil
        }

        let signature = SavedSignature(name: signatureName, strokes: strokes)
        var updated = savedSignatures
        updated.append(signature)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try JSONEncoder().encode(updated)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            savedSignatures = updated
            status = "Saved signature for reuse on this Mac"
            return signature
        } catch {
            status = "Could not save signature: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func removeSavedSignature(id: UUID) -> Bool {
        guard let url = signatureLibraryURL else {
            status = "Could not remove the saved signature."
            return false
        }

        let updated = savedSignatures.filter { $0.id != id }
        guard updated.count != savedSignatures.count else { return false }

        do {
            if updated.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } else {
                let data = try JSONEncoder().encode(updated)
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            savedSignatures = updated
            status = "Removed saved signature"
            return true
        } catch {
            status = "Could not remove saved signature: \(error.localizedDescription)"
            return false
        }
    }

    func presentSignatureSheet() {
        guard document?.page(at: selectedPage) != nil else { return }
        activeSheet = .signature
    }

    @discardableResult
    func placeSignature(strokes: [SignatureStroke], name: String) -> Bool {
        guard let document, let page = document.page(at: selectedPage),
              let image = renderSignature(strokes) else {
            status = "Choose a saved signature or draw one first."
            return false
        }
        let pageBounds = page.bounds(for: .mediaBox)
        let imageSize = CGSize(width: image.width, height: image.height)
        let factor = min(pageBounds.width * 0.32 / imageSize.width, pageBounds.height * 0.12 / imageSize.height)
        let size = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
        let bounds = CGRect(
            x: pageBounds.midX - size.width / 2,
            y: pageBounds.minY + pageBounds.height * 0.14,
            width: size.width,
            height: size.height
        )
        checkpoint("Added signature")
        let annotation = ImagePDFAnnotation(bounds: bounds, image: image)
        annotation.contents = "Signature · \(name)"
        page.addAnnotation(annotation)
        selectedAnnotation = annotation
        selectedAnnotationPageIndex = selectedPage
        activeSheet = nil
        revision += 1
        status = "Placed signature · drag it to position and resize"
        return true
    }
}
