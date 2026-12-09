import Foundation
import PDFKit

public enum PDFPageChangeKind: String, Equatable {
    case unchanged
    case changed
    case added
    case removed
}

public struct PDFTextDifference: Equatable {
    /// Words present in the original page but missing from the revised page.
    public let removedWords: [String]
    /// Words present in the revised page but missing from the original page.
    public let addedWords: [String]

    public var isEmpty: Bool { removedWords.isEmpty && addedWords.isEmpty }
}

public struct PDFPageDifference: Identifiable, Equatable {
    public let originalPageNumber: Int?
    public let revisedPageNumber: Int?
    public let kind: PDFPageChangeKind
    public let textDifference: PDFTextDifference

    public var id: String {
        "o\(originalPageNumber ?? 0)-r\(revisedPageNumber ?? 0)-\(kind.rawValue)"
    }
}

public struct PDFComparisonReport: Equatable {
    public let originalPageCount: Int
    public let revisedPageCount: Int
    public let pageDifferences: [PDFPageDifference]

    public var changedPages: [PDFPageDifference] { pageDifferences.filter { $0.kind == .changed } }
    public var addedPages: [PDFPageDifference] { pageDifferences.filter { $0.kind == .added } }
    public var removedPages: [PDFPageDifference] { pageDifferences.filter { $0.kind == .removed } }
    public var hasChanges: Bool { pageDifferences.contains { $0.kind != .unchanged } }
}

/// Compares extracted page text. This intentionally does not claim to detect
/// visual-only changes such as image edits, color changes, or layout shifts.
public enum PDFComparisonService {
    public static func compare(original: PDFDocument, revised: PDFDocument) -> PDFComparisonReport {
        let originalTexts = (0..<original.pageCount).map { pageText(in: original, at: $0) }
        let revisedTexts = (0..<revised.pageCount).map { pageText(in: revised, at: $0) }
        let originalKeys = originalTexts.map(normalizedPageText)
        let revisedKeys = revisedTexts.map(normalizedPageText)

        // CollectionDifference supplies a bounded-memory sequence alignment,
        // so pages that remain identical stay paired when pages are inserted
        // or removed earlier in the document.
        // Ask how the revised sequence differs from the original so removals
        // are indexed in the original and insertions in the revised.
        let sequenceDifference = revisedKeys.difference(from: originalKeys)
        let removedOffsets = Set(sequenceDifference.removals.compactMap { change -> Int? in
            guard case let .remove(offset, _, _) = change else { return nil }
            return offset
        })
        let insertedOffsets = Set(sequenceDifference.insertions.compactMap { change -> Int? in
            guard case let .insert(offset, _, _) = change else { return nil }
            return offset
        })
        var unchangedPairs: [(Int, Int)] = []
        var oldIndex = 0
        var newIndex = 0

        while oldIndex < originalKeys.count || newIndex < revisedKeys.count {
            if oldIndex < originalKeys.count, removedOffsets.contains(oldIndex) {
                oldIndex += 1
            } else if newIndex < revisedKeys.count, insertedOffsets.contains(newIndex) {
                newIndex += 1
            } else if oldIndex < originalKeys.count, newIndex < revisedKeys.count {
                // Every unmarked offset is an unchanged pair in the diff.
                unchangedPairs.append((oldIndex, newIndex))
                oldIndex += 1
                newIndex += 1
            } else {
                // Defensive fallback for malformed or unexpected diff output.
                if oldIndex < originalKeys.count { oldIndex += 1 }
                if newIndex < revisedKeys.count { newIndex += 1 }
            }
        }

        var output: [PDFPageDifference] = []
        var oldStart = 0
        var newStart = 0

        func appendGap(oldEnd: Int, newEnd: Int) {
            let oldGap = Array(oldStart..<oldEnd)
            let newGap = Array(newStart..<newEnd)
            let pairedCount = min(oldGap.count, newGap.count)
            for offset in 0..<pairedCount {
                let oldPage = oldGap[offset]
                let newPage = newGap[offset]
                output.append(PDFPageDifference(
                    originalPageNumber: oldPage + 1,
                    revisedPageNumber: newPage + 1,
                    kind: .changed,
                    textDifference: wordDifference(originalTexts[oldPage], revisedTexts[newPage])
                ))
            }
            for oldPage in oldGap.dropFirst(pairedCount) {
                output.append(PDFPageDifference(
                    originalPageNumber: oldPage + 1,
                    revisedPageNumber: nil,
                    kind: .removed,
                    textDifference: PDFTextDifference(removedWords: words(originalTexts[oldPage]), addedWords: [])
                ))
            }
            for newPage in newGap.dropFirst(pairedCount) {
                output.append(PDFPageDifference(
                    originalPageNumber: nil,
                    revisedPageNumber: newPage + 1,
                    kind: .added,
                    textDifference: PDFTextDifference(removedWords: [], addedWords: words(revisedTexts[newPage]))
                ))
            }
        }

        for (oldPage, newPage) in unchangedPairs {
            appendGap(oldEnd: oldPage, newEnd: newPage)
            output.append(PDFPageDifference(
                originalPageNumber: oldPage + 1,
                revisedPageNumber: newPage + 1,
                kind: .unchanged,
                textDifference: PDFTextDifference(removedWords: [], addedWords: [])
            ))
            oldStart = oldPage + 1
            newStart = newPage + 1
        }
        appendGap(oldEnd: originalTexts.count, newEnd: revisedTexts.count)

        return PDFComparisonReport(
            originalPageCount: original.pageCount,
            revisedPageCount: revised.pageCount,
            pageDifferences: output
        )
    }

    private static func pageText(in document: PDFDocument, at index: Int) -> String {
        document.page(at: index)?.string ?? ""
    }

    private static func normalizedPageText(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func words(_ text: String) -> [String] {
        normalizedPageText(text).split(separator: " ").map(String.init)
    }

    private static func wordDifference(_ original: String, _ revised: String) -> PDFTextDifference {
        let diff = words(revised).difference(from: words(original))
        return PDFTextDifference(
            removedWords: diff.removals.compactMap { change in
                guard case let .remove(_, element, _) = change else { return nil }
                return element
            },
            addedWords: diff.insertions.compactMap { change in
                guard case let .insert(_, element, _) = change else { return nil }
                return element
            }
        )
    }
}
