import Foundation
import PDFKit

public struct PDFSecurityPermissions: OptionSet, Equatable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let lowQualityPrinting = PDFSecurityPermissions(rawValue: 1 << 0)
    public static let highQualityPrinting = PDFSecurityPermissions(rawValue: 1 << 1)
    public static let documentChanges = PDFSecurityPermissions(rawValue: 1 << 2)
    public static let documentAssembly = PDFSecurityPermissions(rawValue: 1 << 3)
    public static let contentCopying = PDFSecurityPermissions(rawValue: 1 << 4)
    public static let contentAccessibility = PDFSecurityPermissions(rawValue: 1 << 5)
    public static let commenting = PDFSecurityPermissions(rawValue: 1 << 6)
    public static let formFieldEntry = PDFSecurityPermissions(rawValue: 1 << 7)

    public static let all: PDFSecurityPermissions = [
        .lowQualityPrinting, .highQualityPrinting, .documentChanges,
        .documentAssembly, .contentCopying, .contentAccessibility,
        .commenting, .formFieldEntry
    ]

}

enum PDFSecurityFailure: LocalizedError {
    case missingPassword
    case identicalPasswords
    case documentLocked
    case destinationDirectoryUnavailable
    case couldNotWritePDF
    case invalidPDFOutput
    case encryptionVerificationFailed
    case permissionsVerificationFailed
    case metadataVerificationFailed
    case couldNotCopyPDF

    var errorDescription: String? {
        switch self {
        case .missingPassword: "Enter both a user password and an owner password."
        case .identicalPasswords: "Use different user and owner passwords."
        case .documentLocked: "Unlock the PDF before creating a protected or metadata-cleared copy."
        case .destinationDirectoryUnavailable: "The destination folder is unavailable."
        case .couldNotWritePDF: "PDFKit could not write the protected PDF copy."
        case .invalidPDFOutput: "The PDF output could not be verified."
        case .encryptionVerificationFailed: "The output PDF is not encrypted with the supplied password."
        case .permissionsVerificationFailed: "PDFKit did not preserve the requested access restrictions; no output was saved."
        case .metadataVerificationFailed: "The output PDF still contains standard document metadata."
        case .couldNotCopyPDF: "Could not create a writable copy of this PDF."
        }
    }
}

/// PDFKit-backed security operations. Metadata clearing here only strips the
/// standard document attributes exposed by PDFKit; it does not remove page
/// content, attachments, scripts, form data, or hidden objects.
public enum PDFSecurityService {
    public static func writePasswordProtectedCopy(
        of document: PDFDocument,
        to destinationURL: URL,
        userPassword: String,
        ownerPassword: String,
        permissions: PDFSecurityPermissions = .all
    ) throws {
        guard !document.isLocked else { throw PDFSecurityFailure.documentLocked }
        guard !userPassword.isEmpty, !ownerPassword.isEmpty else {
            throw PDFSecurityFailure.missingPassword
        }
        guard userPassword != ownerPassword else {
            throw PDFSecurityFailure.identicalPasswords
        }

        let options: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: userPassword,
            .ownerPasswordOption: ownerPassword,
            .accessPermissionsOption: NSNumber(value: permissions.rawValue)
        ]

        try writeAtomically(to: destinationURL, failure: .couldNotWritePDF) { temporaryURL in
            guard document.write(to: temporaryURL, withOptions: options) else { return false }
            guard let reopenedForUser = PDFDocument(url: temporaryURL),
                  reopenedForUser.isEncrypted,
                  reopenedForUser.isLocked,
                  reopenedForUser.unlock(withPassword: userPassword) else {
                throw PDFSecurityFailure.encryptionVerificationFailed
            }
            guard reopenedForUser.pageCount == document.pageCount else {
                throw PDFSecurityFailure.invalidPDFOutput
            }
            let actualPermissions = PDFSecurityPermissions(rawValue: UInt(reopenedForUser.accessPermissions.rawValue))
            guard normalizedPermissionBits(actualPermissions.rawValue) == normalizedPermissionBits(permissions.rawValue) else {
                throw PDFSecurityFailure.permissionsVerificationFailed
            }

            guard let reopenedForOwner = PDFDocument(url: temporaryURL),
                  reopenedForOwner.isEncrypted,
                  reopenedForOwner.unlock(withPassword: ownerPassword),
                  reopenedForOwner.permissionsStatus == .owner else {
                throw PDFSecurityFailure.encryptionVerificationFailed
            }
            return true
        }
    }

    public static func writeMetadataClearedCopy(of document: PDFDocument, to destinationURL: URL) throws {
        guard !document.isLocked else { throw PDFSecurityFailure.documentLocked }
        guard let sourceData = document.dataRepresentation(),
              let copy = PDFDocument(data: sourceData) else {
            throw PDFSecurityFailure.couldNotCopyPDF
        }

        copy.documentAttributes = [:]
        try writeAtomically(to: destinationURL, failure: .couldNotWritePDF) { temporaryURL in
            guard copy.write(to: temporaryURL),
                  let reopened = PDFDocument(url: temporaryURL) else { return false }
            let remainingAttributes = reopened.documentAttributes ?? [:]
            // Quartz adds these fields when it serializes a PDF. Personal and
            // document-specific metadata should otherwise be absent.
            let writerGeneratedKeys: Set<String> = ["Producer", "CreationDate", "ModDate"]
            let hasUnexpectedMetadata = remainingAttributes.keys.contains { key in
                !writerGeneratedKeys.contains(String(describing: key.base))
            }
            guard !hasUnexpectedMetadata else {
                throw PDFSecurityFailure.metadataVerificationFailed
            }
            guard reopened.pageCount == document.pageCount else {
                throw PDFSecurityFailure.invalidPDFOutput
            }
            return true
        }
    }

    private static func writeAtomically(
        to destinationURL: URL,
        failure: PDFSecurityFailure,
        writer: (URL) throws -> Bool
    ) throws {
        let fileManager = FileManager.default
        let directory = destinationURL.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PDFSecurityFailure.destinationDirectoryUnavailable
        }

        let temporaryURL = directory.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp.pdf"
        )
        defer { try? fileManager.removeItem(at: temporaryURL) }

        guard try writer(temporaryURL) else { throw failure }
        let data: Data
        do {
            data = try Data(contentsOf: temporaryURL, options: .mappedIfSafe)
        } catch {
            throw PDFSecurityFailure.invalidPDFOutput
        }
        guard data.starts(with: Data("%PDF-".utf8)) else {
            throw PDFSecurityFailure.invalidPDFOutput
        }
        do {
            try data.write(to: destinationURL, options: .atomic)
        } catch {
            throw failure
        }
    }

    private static func normalizedPermissionBits(_ bits: UInt) -> UInt {
        var normalized = bits
        if normalized & PDFSecurityPermissions.highQualityPrinting.rawValue != 0 {
            normalized |= PDFSecurityPermissions.lowQualityPrinting.rawValue
        }
        if normalized & PDFSecurityPermissions.documentChanges.rawValue != 0 {
            normalized |= PDFSecurityPermissions.commenting.rawValue | PDFSecurityPermissions.formFieldEntry.rawValue
        }
        if normalized & PDFSecurityPermissions.contentCopying.rawValue != 0 {
            normalized |= PDFSecurityPermissions.contentAccessibility.rawValue
        }
        if normalized & PDFSecurityPermissions.commenting.rawValue != 0 {
            normalized |= PDFSecurityPermissions.formFieldEntry.rawValue
        }
        return normalized
    }
}
