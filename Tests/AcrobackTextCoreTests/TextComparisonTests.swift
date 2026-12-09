import Testing
import AcrobackTextCore

@Suite
struct TextComparisonTests {
    @Test func exactTextMatchesIgnoringCaseAndPunctuation() {
        #expect(extractedTextMatchesOCR("JR 176 — Free Parking", "jr 176: free parking"))
    }

    @Test func selectedWholeTokensMatchWithinAnOCRLine() {
        #expect(extractedTextMatchesOCR("JR 176", "JR 176 Airbnb Kuching"))
    }

    @Test func oneDigitDoesNotMatchAsSubstringOfLongerOCRText() {
        #expect(!extractedTextMatchesOCR("1", "JR 176 Airbnb Kuching 3BR Home for 6"))
    }

    @Test func numberDoesNotMatchAsPartOfAnotherNumber() {
        #expect(!extractedTextMatchesOCR("176", "JR 1176 Airbnb Kuching"))
    }

    @Test func everyExtractedTokenMustMatchOCR() {
        #expect(!extractedTextMatchesOCR("JR 176 Airbnb Kuching 1", "JR 176 Airbnb Kuching"))
        #expect(!extractedTextMatchesOCR("JR 176 176", "JR 176"))
        #expect(!extractedTextMatchesOCR("176 JR", "JR 176"))
    }

    @Test func unrelatedTextDoesNotMatch() {
        #expect(!extractedTextMatchesOCR("Check-in Wednesday", "Checkout Sunday"))
    }

    @Test func missingOCRAndPunctuationOnlyTextDoNotMatch() {
        #expect(!extractedTextMatchesOCR("1", nil))
        #expect(!extractedTextMatchesOCR("---", "JR 176"))
    }

    @Test func readabilityHandlesEmptyNumericAndPunctuationText() {
        #expect(!isReadablePDFText("  \n"))
        #expect(isReadablePDFText("1"))
        #expect(!isReadablePDFText("---"))
        #expect(isReadablePDFText("JR 176"))
    }
}
