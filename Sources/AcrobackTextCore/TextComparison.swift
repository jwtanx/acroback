import Foundation

public func isReadablePDFText(_ text: String) -> Bool {
    let visible = text.filter { !$0.isWhitespace }
    guard !visible.isEmpty else { return false }
    let lettersAndNumbers = visible.filter { $0.isLetter || $0.isNumber }
    return Double(lettersAndNumbers.count) / Double(visible.count) >= 0.45
}

private func normalizedTextForComparison(_ text: String) -> String {
    text.lowercased().filter { $0.isLetter || $0.isNumber }
}

private func textTokensForComparison(_ text: String) -> [String] {
    text.lowercased()
        .split { !$0.isLetter && !$0.isNumber }
        .map(String.init)
}

public func extractedTextMatchesOCR(_ extractedText: String, _ recognizedText: String?) -> Bool {
    guard let recognizedText else { return false }
    let extracted = normalizedTextForComparison(extractedText)
    let recognized = normalizedTextForComparison(recognizedText)
    guard !extracted.isEmpty, !recognized.isEmpty else { return false }
    if extracted == recognized { return true }

    // PDF text maps can return a tiny fragment (for example, "1") for a
    // visually selected title. Substring matching treated that fragment as a
    // match anywhere in the OCR result and bypassed the visual replacement.
    // Compare whole tokens so short digits only match when OCR sees that exact token.
    let extractedTokens = textTokensForComparison(extractedText)
    let recognizedTokens = textTokensForComparison(recognizedText)
    guard !extractedTokens.isEmpty, !recognizedTokens.isEmpty else { return false }

    var searchIndex = 0
    for extractedToken in extractedTokens {
        guard searchIndex < recognizedTokens.count,
              let matchIndex = recognizedTokens[searchIndex...].firstIndex(of: extractedToken) else { return false }
        searchIndex = matchIndex + 1
    }
    return true
}
