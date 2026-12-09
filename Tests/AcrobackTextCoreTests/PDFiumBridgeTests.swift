import Foundation
import PDFKit
import Testing
import AcrobackPDFiumBridge

@Suite
struct PDFiumBridgeTests {
    @Test func replacesUniqueTextAndProducesReadablePDF() throws {
        let input = Self.makePDF(text: "hello")
        let result = Self.replace("hello", with: "world", in: input)
        #expect(result.success)
        #expect(result.output != nil)

        let document = try #require(result.output.flatMap(PDFDocument.init(data:)))
        let pageText = try #require(document.page(at: 0)?.string)
        #expect(pageText.contains("world"))
    }

    @Test func rejectsOverlappingOccurrencesAsAmbiguous() {
        let input = Self.makePDF(text: "aaa")
        let result = Self.replace("aa", with: "x", in: input)
        #expect(!result.success)
        #expect(result.output == nil)
        #expect(result.error.contains("more than once"))
    }

    private static func replace(_ selected: String, with replacement: String, in input: Data)
        -> (success: Bool, output: Data?, error: String) {
        let selectedUTF16 = Array(selected.utf16) + [0]
        let replacementUTF16 = Array(replacement.utf16) + [0]
        var outputBytes: UnsafeMutablePointer<UInt8>?
        var outputLength = 0
        var errorBuffer = [CChar](repeating: 0, count: 512)

        let success = input.withUnsafeBytes { inputBuffer in
            selectedUTF16.withUnsafeBufferPointer { selectedBuffer in
                replacementUTF16.withUnsafeBufferPointer { replacementBuffer in
                    errorBuffer.withUnsafeMutableBufferPointer { error in
                        AcrobackPDFReplaceEmbeddedText(
                            inputBuffer.bindMemory(to: UInt8.self).baseAddress,
                            input.count,
                            0,
                            selectedBuffer.baseAddress,
                            replacementBuffer.baseAddress,
                            &outputBytes,
                            &outputLength,
                            error.baseAddress,
                            error.count
                        )
                    }
                }
            }
        }

        let error = errorBuffer.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map(String.init(cString:)) ?? ""
        }
        let output: Data? = outputBytes.flatMap { bytes -> Data? in
            defer { AcrobackPDFFreeBytes(bytes) }
            guard success == 1, outputLength > 0 else { return nil }
            return Data(bytes: bytes, count: outputLength)
        }
        return (success == 1, output, error)
    }

    private static func makePDF(text: String) -> Data {
        let content = "BT /F1 12 Tf 72 720 Td (\(text)) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        ]

        var pdf = "%PDF-1.4\n"
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xrefOffset = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() {
            pdf += String(format: "%010d 00000 n \n", offset)
        }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xrefOffset)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}
