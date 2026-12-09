import AppKit
import PDFKit
import Vision

func readableText(for selection: PDFSelection, on page: PDFPage) -> String? {
    guard let pageText = page.string, !pageText.isEmpty else { return nil }

    let selectedLines = selection.selectionsByLine()
        .map { $0.bounds(for: page) }
        .filter { !$0.isNull && !$0.isEmpty }
        .sorted {
            if abs($0.midY - $1.midY) > 0.5 { return $0.midY > $1.midY }
            return $0.minX < $1.minX
        }
    guard !selectedLines.isEmpty else { return nil }

    let source = pageText as NSString
    var matchesByLine = Array(repeating: [NSRange](), count: selectedLines.count)
    var location = 0

    while location < source.length {
        let characterRange = source.rangeOfComposedCharacterSequence(at: location)
        let character = source.substring(with: characterRange)
        let nextLocation = characterRange.location + characterRange.length
        location = nextLocation

        guard !character.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let characterSelection = page.selection(for: characterRange) else { continue }
        let characterBounds = characterSelection.bounds(for: page)
        guard !characterBounds.isNull, !characterBounds.isEmpty else { continue }

        var bestLineIndex: Int?
        var bestOverlap = 0.0
        for (lineIndex, lineBounds) in selectedLines.enumerated() {
            let overlap = characterBounds.intersection(lineBounds)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let horizontalCoverage = overlap.width / characterBounds.width
            let verticalCoverage = overlap.height / characterBounds.height
            guard horizontalCoverage >= 0.35, verticalCoverage >= 0.35 else { continue }
            let score = horizontalCoverage * verticalCoverage
            if score > bestOverlap {
                bestOverlap = score
                bestLineIndex = lineIndex
            }
        }
        if let bestLineIndex {
            matchesByLine[bestLineIndex].append(characterRange)
        }
    }

    let recoveredLines = matchesByLine.compactMap { ranges -> String? in
        guard let first = ranges.map(\.location).min(),
              let end = ranges.map({ $0.location + $0.length }).max(),
              end > first else { return nil }
        let value = source.substring(with: NSRange(location: first, length: end - first))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    guard !recoveredLines.isEmpty else { return nil }
    return recoveredLines.joined(separator: "\n")
}

struct RecognizedPDFText {
    let string: String
    let bounds: CGRect
}

func recognizedTextRanges(in text: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var wordStart: String.Index?

    for index in text.indices {
        if text[index].isWhitespace {
            if let start = wordStart {
                ranges.append(start..<index)
                wordStart = nil
            }
        } else if wordStart == nil {
            wordStart = index
        }
    }
    if let wordStart {
        ranges.append(wordStart..<text.endIndex)
    }
    return ranges
}

func renderedPageImage(_ page: PDFPage) -> CGImage? {
    let pageBounds = page.bounds(for: .mediaBox)
    guard !pageBounds.isEmpty else { return nil }
    let requestedSize = CGSize(width: ceil(pageBounds.width * 3), height: ceil(pageBounds.height * 3))
    let thumbnail = page.thumbnail(of: requestedSize, for: .mediaBox)
    var proposedBounds = CGRect(origin: .zero, size: requestedSize)
    guard let pageImage = thumbnail.cgImage(forProposedRect: &proposedBounds, context: nil, hints: nil),
          pageImage.width > 0, pageImage.height > 0 else { return nil }
    return pageImage
}

func recognizedText(in page: PDFPage, bounds: CGRect) -> RecognizedPDFText? {
    let pageBounds = page.bounds(for: .mediaBox)
    guard let pageImage = renderedPageImage(page) else { return nil }

    // Leave enough room to recognize a whole word when the drag lands close
    // to the glyph edges, then filter OCR results back to the user's selection.
    let recognitionMargin = max(6, min(18, bounds.height * 0.65))
    let cropBounds = bounds.insetBy(dx: -recognitionMargin, dy: -recognitionMargin).intersection(pageBounds)
    guard !cropBounds.isNull, !cropBounds.isEmpty else { return nil }
    let scaleX = CGFloat(pageImage.width) / pageBounds.width
    let scaleY = CGFloat(pageImage.height) / pageBounds.height
    let imageBounds = CGRect(x: 0, y: 0, width: CGFloat(pageImage.width), height: CGFloat(pageImage.height))
    let cropRect = CGRect(
        x: (cropBounds.minX - pageBounds.minX) * scaleX,
        y: (pageBounds.maxY - cropBounds.maxY) * scaleY,
        width: cropBounds.width * scaleX,
        height: cropBounds.height * scaleY
    ).integral.intersection(imageBounds)
    guard !cropRect.isNull, !cropRect.isEmpty, let crop = pageImage.cropping(to: cropRect) else { return nil }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(cgImage: crop).perform([request])
    } catch {
        return nil
    }

    let observations = (request.results ?? []).sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02 {
                return $0.boundingBox.midY > $1.boundingBox.midY
            }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }

    func mappedPageBounds(for normalizedBounds: CGRect) -> CGRect {
        let imageMinX = cropRect.minX + normalizedBounds.minX * cropRect.width
        let imageMaxX = cropRect.minX + normalizedBounds.maxX * cropRect.width
        let imageTopY = cropRect.minY + (1 - normalizedBounds.maxY) * cropRect.height
        let imageBottomY = cropRect.minY + (1 - normalizedBounds.minY) * cropRect.height
        return CGRect(
            x: pageBounds.minX + imageMinX / scaleX,
            y: pageBounds.maxY - imageBottomY / scaleY,
            width: (imageMaxX - imageMinX) / scaleX,
            height: (imageBottomY - imageTopY) / scaleY
        )
    }

    var selectedLines: [String] = []
    var selectedBounds = CGRect.null
    for observation in observations {
        guard let candidate = observation.topCandidates(1).first else { continue }
        var selectedWords: [String] = []
        for range in recognizedTextRanges(in: candidate.string) {
            guard let rangeBox = try? candidate.boundingBox(for: range) else { continue }
            let wordBounds = mappedPageBounds(for: rangeBox.boundingBox)
            let overlap = wordBounds.intersection(bounds)
            guard !overlap.isNull, !overlap.isEmpty,
                  overlap.width / max(1, wordBounds.width) >= 0.25,
                  overlap.height / max(1, wordBounds.height) >= 0.15 else { continue }
            selectedWords.append(String(candidate.string[range]))
            selectedBounds = selectedBounds.isNull ? wordBounds : selectedBounds.union(wordBounds)
        }
        if !selectedWords.isEmpty {
            selectedLines.append(selectedWords.joined(separator: " "))
        }
    }

    guard !selectedLines.isEmpty, !selectedBounds.isNull else { return nil }
    return RecognizedPDFText(string: selectedLines.joined(separator: "\n"), bounds: selectedBounds)
}

func uniformBackgroundColor(on page: PDFPage, around textBounds: CGRect) -> NSColor? {
    let pageBounds = page.bounds(for: .mediaBox)
    guard let pageImage = renderedPageImage(page) else { return nil }
    let bitmap = NSBitmapImageRep(cgImage: pageImage)
    let scaleX = CGFloat(pageImage.width) / pageBounds.width
    let scaleY = CGFloat(pageImage.height) / pageBounds.height
    let gap: CGFloat = 6
    let points = [
        CGPoint(x: textBounds.minX - gap, y: textBounds.midY),
        CGPoint(x: textBounds.maxX + gap, y: textBounds.midY),
        CGPoint(x: textBounds.midX, y: textBounds.minY - gap),
        CGPoint(x: textBounds.midX, y: textBounds.maxY + gap),
        CGPoint(x: textBounds.minX - gap, y: textBounds.minY - gap),
        CGPoint(x: textBounds.maxX + gap, y: textBounds.minY - gap),
        CGPoint(x: textBounds.minX - gap, y: textBounds.maxY + gap),
        CGPoint(x: textBounds.maxX + gap, y: textBounds.maxY + gap)
    ].filter { pageBounds.insetBy(dx: -1, dy: -1).contains($0) }

    let samples = points.compactMap { point -> NSColor? in
        let x = Int((point.x - pageBounds.minX) * scaleX)
        let y = Int((pageBounds.maxY - point.y) * scaleY)
        return bitmap.colorAt(x: min(bitmap.pixelsWide - 1, max(0, x)),
                              y: min(bitmap.pixelsHigh - 1, max(0, y)))?.usingColorSpace(.deviceRGB)
    }
    guard samples.count >= 3 else { return nil }
    let red = samples.map(\.redComponent).reduce(0, +) / CGFloat(samples.count)
    let green = samples.map(\.greenComponent).reduce(0, +) / CGFloat(samples.count)
    let blue = samples.map(\.blueComponent).reduce(0, +) / CGFloat(samples.count)
    let alpha = samples.map(\.alphaComponent).reduce(0, +) / CGFloat(samples.count)
    let color = NSColor(deviceRed: red, green: green, blue: blue, alpha: alpha)
    let isUniform = samples.allSatisfy { sample in
        max(abs(sample.redComponent - red), abs(sample.greenComponent - green), abs(sample.blueComponent - blue)) < 0.12
    }
    return isUniform ? color : nil
}
