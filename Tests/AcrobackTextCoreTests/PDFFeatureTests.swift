import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import AcrobackPDFFeatures

@Suite
struct PDFFeatureTests {
    @Test func textAndRTFConversionsRoundTripReadableContent() throws {
        let pdf = try AcrobackPDFConversion.plainTextToPDF("Acroback conversion sample")
        #expect(try AcrobackPDFConversion.extractText(fromPDF: pdf).contains("Acroback conversion sample"))

        let rtf = try AcrobackPDFConversion.pdfToRTF(pdf)
        let convertedBack = try AcrobackPDFConversion.rtfToPDF(rtf)
        #expect(try AcrobackPDFConversion.extractText(fromPDF: convertedBack).contains("Acroback conversion sample"))
    }

    @Test func imageConversionAndCompressionPreservePageCount() throws {
        let image = makePNGImage()
        let imagePDF = try AcrobackPDFConversion.imagesToPDF([image, image], dpi: 144)
        let document = try #require(PDFDocument(data: imagePDF))
        #expect(document.pageCount == 2)

        let exported = try AcrobackPDFConversion.pagesAsImages(
            fromPDF: imagePDF,
            format: .png,
            options: .init(dpi: 72)
        )
        #expect(exported.count == 2)
        #expect(exported.allSatisfy { $0.starts(with: Data([0x89, 0x50, 0x4e, 0x47])) })

        let optimized = try AcrobackPDFConversion.compressPDF(imagePDF, mode: .pdfKitImageOptimization)
        #expect(optimized.outputByteCount == optimized.data.count)
        #expect(PDFDocument(data: optimized.data)?.pageCount == 2)

        let rasterized = try AcrobackPDFConversion.compressPDF(
            imagePDF,
            mode: .rasterized(dpi: 72, jpegQuality: 0.65)
        )
        #expect(rasterized.isLossy)
        #expect(PDFDocument(data: rasterized.data)?.pageCount == 2)

        let textPDF = makeTextPDF(["Selectable after optimization"])
        let textOptimized = try AcrobackPDFConversion.compressPDF(textPDF, mode: .pdfKitImageOptimization)
        #expect(try AcrobackPDFConversion.extractText(fromPDF: textOptimized.data).contains("Selectable after optimization"))
    }

    @Test func imageConversionAppliesExifOrientation() throws {
        let orientedJPEG = makeOrientedJPEGImage()
        let pdf = try AcrobackPDFConversion.imagesToPDF([orientedJPEG], dpi: 72)
        let page = try #require(PDFDocument(data: pdf)?.page(at: 0))
        let bounds = page.bounds(for: .mediaBox)
        #expect(abs(bounds.width - 120) < 0.1)
        #expect(abs(bounds.height - 240) < 0.1)
    }

    @Test func stickyNoteAndMarkupRoundTripAsPDFAnnotations() throws {
        let data = makeTextPDF(["Acroback comments test"])
        let document = try #require(PDFDocument(data: data))
        let page = try #require(document.page(at: 0))
        let note = try #require(PDFCommentMarkupService.makeStickyNote(
            contents: "Review this section",
            on: page,
            at: CGPoint(x: 600, y: 780)
        ))
        #expect(page.bounds(for: .cropBox).contains(note.bounds))
        page.addAnnotation(note)

        let selection = try #require(page.selection(for: NSRange(location: 0, length: 8)))
        let markups = PDFCommentMarkupService.makeMarkups(for: selection, kind: .highlight)
        #expect(!markups.isEmpty)
        for item in markups {
            #expect(item.page === page)
            let quad = try #require(item.annotation.quadrilateralPoints?.first?.pointValue)
            #expect(quad.x > 0)
            #expect(quad.y > 0)
            #expect(abs(quad.x - item.annotation.bounds.minX) < 0.1)
            #expect(abs(quad.y - item.annotation.bounds.maxY) < 0.1)
            item.page.addAnnotation(item.annotation)
        }
        for kind in [PDFCommentMarkupKind.underline, .strikethrough] {
            for item in PDFCommentMarkupService.makeMarkups(for: selection, kind: kind, comment: "Review") {
                item.page.addAnnotation(item.annotation)
            }
        }

        let saved = try #require(document.dataRepresentation())
        let reopened = try #require(PDFDocument(data: saved))
        let annotations = try #require(reopened.page(at: 0)).annotations
        #expect(annotations.contains { $0.type == "Text" && $0.contents == "Review this section" })
        #expect(annotations.contains { $0.type == "Highlight" })
        #expect(annotations.contains { $0.type == "Underline" && $0.contents == "Review" })
        #expect(annotations.contains { $0.type == "StrikeOut" && $0.contents == "Review" })
    }

    @Test func textComparisonFindsChangedAddedAndRemovedPages() throws {
        let original = try #require(PDFDocument(data: makeTextPDF(["Alpha beta", "Keep this"])))
        let revised = try #require(PDFDocument(data: makeTextPDF(["Alpha gamma", "Keep this", "New page"])))
        let report = PDFComparisonService.compare(original: original, revised: revised)

        #expect(report.changedPages.count == 1)
        #expect(report.changedPages.first?.textDifference.removedWords == ["beta"])
        #expect(report.changedPages.first?.textDifference.addedWords == ["gamma"])
        #expect(report.addedPages.map(\.revisedPageNumber) == [3])
        #expect(report.hasChanges)
    }

    @Test func comparisonAlignsInsertedAndRemovedPages() throws {
        let original = try #require(PDFDocument(data: makeTextPDF(["One", "Two", "Three"])))
        let revised = try #require(PDFDocument(data: makeTextPDF(["One", "Inserted", "Two"])))
        let report = PDFComparisonService.compare(original: original, revised: revised)

        #expect(report.addedPages.map(\.revisedPageNumber) == [2])
        #expect(report.removedPages.map(\.originalPageNumber) == [3])
    }

    @Test func passwordProtectionAndMetadataClearingAreVerifiedCopies() throws {
        let source = try #require(PDFDocument(data: makeTextPDF(["Private page text"])))
        source.documentAttributes = [
            AnyHashable(PDFDocumentAttribute.titleAttribute): "Private title",
            AnyHashable(PDFDocumentAttribute.authorAttribute): "Private author",
            AnyHashable(PDFDocumentAttribute.keywordsAttribute): ["secret"]
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let protectedURL = directory.appendingPathComponent("protected.pdf")
        try PDFSecurityService.writePasswordProtectedCopy(
            of: source,
            to: protectedURL,
            userPassword: "read-pass-123",
            ownerPassword: "owner-pass-456",
            permissions: .all
        )
        let protected = try #require(PDFDocument(url: protectedURL))
        #expect(protected.isEncrypted)
        #expect(protected.isLocked)
        #expect(protected.unlock(withPassword: "read-pass-123"))
        #expect(protected.pageCount == source.pageCount)
        let lockedAgain = try #require(PDFDocument(url: protectedURL))
        #expect(!lockedAgain.unlock(withPassword: "wrong-password"))

        let scrubbedURL = directory.appendingPathComponent("metadata-cleared.pdf")
        try PDFSecurityService.writeMetadataClearedCopy(of: source, to: scrubbedURL)
        let scrubbed = try #require(PDFDocument(url: scrubbedURL))
        let attributes = scrubbed.documentAttributes ?? [:]
        #expect(attributes[AnyHashable(PDFDocumentAttribute.titleAttribute)] == nil)
        #expect(attributes[AnyHashable(PDFDocumentAttribute.authorAttribute)] == nil)
        #expect(attributes[AnyHashable(PDFDocumentAttribute.keywordsAttribute)] == nil)
        #expect(scrubbed.pageCount == source.pageCount)
    }

    @Test func unsupportedPasswordRestrictionsFailWithoutWritingOutput() throws {
        let source = try #require(PDFDocument(data: makeTextPDF(["Security test"])))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("restricted.pdf")

        #expect(throws: PDFSecurityFailure.permissionsVerificationFailed) {
            try PDFSecurityService.writePasswordProtectedCopy(
                of: source,
                to: output,
                userPassword: "user-pass-123",
                ownerPassword: "owner-pass-456",
                permissions: [.lowQualityPrinting]
            )
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func redactionBurnsPixelsAndSanitizationDropsSourceObjects() throws {
        let fixture = try #require(PDFDocument(data: makeRedactionFixturePDF(text: "UNIQUE-REDACTION-TOKEN")))
        fixture.documentAttributes = [
            AnyHashable(PDFDocumentAttribute.titleAttribute): "Sensitive title",
            AnyHashable(PDFDocumentAttribute.authorAttribute): "Sensitive author"
        ]
        let page = try #require(fixture.page(at: 0))
        let note = PDFAnnotation(bounds: CGRect(x: 400, y: 700, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "Sensitive comment"
        page.addAnnotation(note)
        let sourceData = try #require(fixture.dataRepresentation())

        let redactedData = try PDFRedactionService.makeSanitizedCopy(
            from: sourceData,
            redactions: [
                PDFRedactionRegion(pageIndex: 0, bounds: CGRect(x: 95, y: 595, width: 110, height: 60)),
                PDFRedactionRegion(pageIndex: 0, bounds: CGRect(x: 95, y: 395, width: 300, height: 42))
            ],
            dpi: 150
        )
        let redacted = try #require(PDFDocument(data: redactedData))
        let redactedPage = try #require(redacted.page(at: 0))
        #expect(redacted.pageCount == 1)
        #expect((redacted.string ?? "").isEmpty)
        #expect(redactedPage.annotations.isEmpty)
        #expect(redacted.documentAttributes?[AnyHashable(PDFDocumentAttribute.titleAttribute)] == nil)
        #expect(redacted.documentAttributes?[AnyHashable(PDFDocumentAttribute.authorAttribute)] == nil)
        #expect(redactedData.range(of: Data("UNIQUE-REDACTION-TOKEN".utf8)) == nil)

        let sourceImageData = try #require(AcrobackPDFConversion.pagesAsImages(
            fromPDF: sourceData, format: .png, options: .init(dpi: 72)
        ).first)
        let redactedImageData = try #require(AcrobackPDFConversion.pagesAsImages(
            fromPDF: redactedData, format: .png, options: .init(dpi: 72)
        ).first)
        let sourceImage = try #require(CGImageSourceCreateWithData(sourceImageData as CFData, nil))
        let redactedImage = try #require(CGImageSourceCreateWithData(redactedImageData as CFData, nil))
        let sourceBitmap = NSBitmapImageRep(cgImage: try #require(CGImageSourceCreateImageAtIndex(sourceImage, 0, nil)))
        let redactedBitmap = NSBitmapImageRep(cgImage: try #require(CGImageSourceCreateImageAtIndex(redactedImage, 0, nil)))
        let candidateY = [625, sourceBitmap.pixelsHigh - 625]
        let sourceRedPixel = try #require(candidateY.first { y in
            guard let color = sourceBitmap.colorAt(x: 150, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return color.redComponent > 0.8 && color.greenComponent < 0.25 && color.blueComponent < 0.25
        })
        let coveredPixel = try #require(redactedBitmap.colorAt(x: 150, y: sourceRedPixel)?.usingColorSpace(.deviceRGB))
        #expect(coveredPixel.redComponent < 0.08)
        #expect(coveredPixel.greenComponent < 0.08)
        #expect(coveredPixel.blueComponent < 0.08)
    }

    @Test func standardPDFTextAndCheckboxWidgetsRoundTrip() throws {
        let document = try #require(PDFDocument(data: makeTextPDF(["PDF forms"])))
        let page = try #require(document.page(at: 0))
        let textField = PDFFormService.addTextField(
            named: "customer_name",
            bounds: CGRect(x: 72, y: 650, width: 220, height: 28),
            to: page
        )
        textField.widgetStringValue = "Ada Lovelace"
        let checkbox = PDFFormService.addCheckBox(
            named: "approved",
            bounds: CGRect(x: 72, y: 600, width: 22, height: 22),
            to: page
        )
        checkbox.buttonWidgetState = PDFWidgetCellState(rawValue: 1)!

        let saved = try #require(document.dataRepresentation())
        let reopened = try #require(PDFDocument(data: saved))
        let fields = PDFFormService.fields(in: reopened)
        #expect(fields.count == 2)
        let reopenedText = try #require(fields.first { $0.name == "customer_name" }?.annotation)
        let reopenedCheckbox = try #require(fields.first { $0.name == "approved" }?.annotation)
        #expect(reopenedText.widgetFieldType == .text)
        #expect(reopenedText.widgetStringValue == "Ada Lovelace")
        #expect(reopenedCheckbox.widgetFieldType == .button)
        #expect(reopenedCheckbox.widgetControlType == .checkBoxControl)
        #expect(reopenedCheckbox.buttonWidgetState.rawValue == 1)
    }

    @Test func officeFormatsConvertToAndFromPDFWhenLibreOfficeIsInstalled() throws {
        guard let executable = try? LibreOfficeConversionService.discoverExecutable() else {
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourcePDF = directory.appendingPathComponent("source.pdf")
        try makeTextPDF(["Office conversion sample"]).write(to: sourcePDF)

        let wordURL = directory.appendingPathComponent("output.docx")
        let wordResult = try LibreOfficeConversionService.convert(
            inputURL: sourcePDF,
            to: .docx,
            outputURL: wordURL,
            executableURL: executable
        )
        #expect(wordResult.outputByteCount > 0)
        #expect(wordResult.notes.contains { $0.localizedCaseInsensitiveContains("PDF-to-DOCX") })

        let workbookURL = directory.appendingPathComponent("output.xlsx")
        let workbookResult = try LibreOfficeConversionService.convert(
            inputURL: sourcePDF,
            to: .xlsx,
            outputURL: workbookURL,
            executableURL: executable
        )
        #expect(workbookResult.outputByteCount > 0)
        #expect(workbookResult.notes.contains { $0.localizedCaseInsensitiveContains("one row per PDF page") })

        let slidesURL = directory.appendingPathComponent("output.pptx")
        let slidesResult = try LibreOfficeConversionService.convert(
            inputURL: sourcePDF,
            to: .pptx,
            outputURL: slidesURL,
            executableURL: executable
        )
        #expect(slidesResult.outputByteCount > 0)
        #expect(slidesResult.notes.contains { $0.localizedCaseInsensitiveContains("not editable") })

        for (officeURL, name) in [(wordURL, "word.pdf"), (workbookURL, "workbook.pdf"), (slidesURL, "slides.pdf")] {
            let pdfURL = directory.appendingPathComponent(name)
            let result = try LibreOfficeConversionService.convert(
                inputURL: officeURL,
                to: .pdf,
                outputURL: pdfURL,
                executableURL: executable
            )
            #expect(result.outputByteCount > 0)
            #expect((PDFDocument(url: pdfURL)?.pageCount ?? 0) > 0)
            if officeURL.pathExtension == "pptx" {
                #expect(PDFDocument(url: pdfURL)?.pageCount == 1)
            }
        }
    }

    @Test func searchableOCRCopyIsValidAndDoesNotReplaceItsSource() async throws {
        let scan = makeScannedPDF(text: "ACROBACK OCR 826")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.pdf")
        let copyURL = directory.appendingPathComponent("searchable.pdf")
        try scan.write(to: sourceURL)

        try await AcrobackOCR.writeSearchableCopy(data: scan, to: copyURL, protectingSourceAt: sourceURL)
        let searchable = try Data(contentsOf: copyURL)
        let reopened = try #require(PDFDocument(data: searchable))
        #expect(reopened.pageCount == 1)
        #expect((reopened.string ?? "").localizedCaseInsensitiveContains("ACROBACK"))
        #expect(PDFDocument(data: scan)?.page(at: 0)?.string?.isEmpty != false)
        #expect(try Data(contentsOf: sourceURL) == scan)
        #expect(try await AcrobackOCR.extractText(from: scan).localizedCaseInsensitiveContains("ACROBACK"))

        do {
            try await AcrobackOCR.writeSearchableCopy(data: scan, to: sourceURL, protectingSourceAt: sourceURL)
            Issue.record("OCR should refuse to overwrite its source.")
        } catch PDFOCRError.sourceAndDestinationAreSame {
            #expect(try Data(contentsOf: sourceURL) == scan)
        }
    }

    private func makeTextPDF(_ pages: [String]) -> Data {
        let output = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &mediaBox, nil)!
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        for text in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    private func makeRedactionFixturePDF(text: String) -> Data {
        let output = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &mediaBox, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(mediaBox)
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 100, y: 600, width: 100, height: 50))
        let font = CTFontCreateWithName("Helvetica" as CFString, 22, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ]))
        context.textPosition = CGPoint(x: 100, y: 400)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return output as Data
    }

    private func makePNGImage() -> Data {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 240,
            pixelsHigh: 120,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 240, height: 120).fill()
        NSColor.systemBlue.setFill()
        NSRect(x: 25, y: 25, width: 190, height: 70).fill()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])!
    }

    private func makeOrientedJPEGImage() -> Data {
        let source = CGImageSourceCreateWithData(makePNGImage() as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6],
            kCGImageDestinationLossyCompressionQuality: 0.85
        ] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func makeScannedPDF(text: String) -> Data {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1200,
            pixelsHigh: 400,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 400).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 96, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        (text as NSString).draw(at: NSPoint(x: 80, y: 150), withAttributes: attributes)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: 1200, height: 400))
        image.addRepresentation(bitmap)
        let document = PDFDocument()
        document.insert(PDFPage(image: image)!, at: 0)
        return document.dataRepresentation()!
    }
}
