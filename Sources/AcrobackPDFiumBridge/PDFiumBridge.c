#include "AcrobackPDFiumBridge.h"

#include "vendor/fpdf_edit.h"
#include "vendor/fpdf_save.h"
#include "vendor/fpdf_text.h"
#include "vendor/fpdfview.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    FPDF_FILEWRITE base;
    uint8_t *bytes;
    size_t length;
    size_t capacity;
    int failed;
} AcrobackMemoryWriter;

typedef struct {
    FPDF_PAGEOBJECT object;
    FPDF_PAGEOBJECT parentForm;
    int pageObjectIndex;
    unsigned long formObjectIndex;
    size_t selectedOffset;
    size_t contentLength;
    uint16_t *content;
    size_t matches;
} AcrobackTextMatch;

static pthread_once_t g_pdfiumInitOnce = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_pdfiumMutex = PTHREAD_MUTEX_INITIALIZER;

static void AcrobackInitializePDFium(void) {
    FPDF_InitLibrary();
}

static void AcrobackSetError(char *buffer, size_t capacity, const char *message) {
    if (buffer == NULL || capacity == 0) return;
    snprintf(buffer, capacity, "%s", message != NULL ? message : "PDF edit failed.");
}

static int AcrobackWriteBlock(FPDF_FILEWRITE *fileWrite,
                              const void *data,
                              unsigned long size) {
    AcrobackMemoryWriter *writer = (AcrobackMemoryWriter *)fileWrite;
    if (size == 0) return writer->failed ? 0 : 1;
    if (data == NULL) {
        writer->failed = 1;
        return 0;
    }
    if (writer->failed || (size_t)size > SIZE_MAX - writer->length) {
        writer->failed = 1;
        return 0;
    }

    size_t required = writer->length + (size_t)size;
    if (required > writer->capacity) {
        size_t newCapacity = writer->capacity == 0 ? 65536 : writer->capacity;
        while (newCapacity < required) {
            if (newCapacity > SIZE_MAX / 2) {
                newCapacity = required;
                break;
            }
            newCapacity *= 2;
        }
        uint8_t *newBytes = (uint8_t *)realloc(writer->bytes, newCapacity);
        if (newBytes == NULL) {
            writer->failed = 1;
            return 0;
        }
        writer->bytes = newBytes;
        writer->capacity = newCapacity;
    }

    memcpy(writer->bytes + writer->length, data, (size_t)size);
    writer->length = required;
    return 1;
}

static size_t AcrobackUTF16Length(const uint16_t *text) {
    if (text == NULL) return 0;
    size_t length = 0;
    while (text[length] != 0) length++;
    return length;
}

static size_t AcrobackCountMatches(const uint16_t *haystack,
                                   size_t haystackLength,
                                   const uint16_t *needle,
                                   size_t needleLength,
                                   size_t *firstOffset) {
    if (needleLength == 0 || haystackLength < needleLength) return 0;

    size_t count = 0;
    for (size_t offset = 0; offset <= haystackLength - needleLength; offset++) {
        if (memcmp(haystack + offset, needle, needleLength * sizeof(uint16_t)) == 0) {
            if (count == 0 && firstOffset != NULL) *firstOffset = offset;
            count++;
        }
    }
    return count;
}

static void AcrobackFindInPageObject(FPDF_PAGEOBJECT object,
                                     FPDF_PAGEOBJECT parentForm,
                                     int pageObjectIndex,
                                     unsigned long formObjectIndex,
                                     FPDF_TEXTPAGE textPage,
                                     const uint16_t *selected,
                                     size_t selectedLength,
                                     AcrobackTextMatch *match) {
    if (object == NULL) return;

    int type = FPDFPageObj_GetType(object);
    if (type == FPDF_PAGEOBJ_TEXT) {
        unsigned long bytes = FPDFTextObj_GetText(object, textPage, NULL, 0);
        if (bytes < sizeof(uint16_t) || bytes > (unsigned long)(SIZE_MAX - sizeof(uint16_t))) return;

        size_t capacity = (size_t)bytes + sizeof(uint16_t);
        uint16_t *content = (uint16_t *)calloc(1, capacity);
        if (content == NULL) return;

        unsigned long written = FPDFTextObj_GetText(object,
                                                   textPage,
                                                   (FPDF_WCHAR *)content,
                                                   bytes);
        if (written == 0 || written > bytes) {
            free(content);
            return;
        }

        size_t contentLength = (size_t)written / sizeof(uint16_t);
        if (contentLength > 0 && content[contentLength - 1] == 0) contentLength--;

        size_t offset = 0;
        size_t count = AcrobackCountMatches(content,
                                            contentLength,
                                            selected,
                                            selectedLength,
                                            &offset);
        if (count > 0) {
            match->matches += count;
            if (match->object == NULL) {
                match->object = object;
                match->parentForm = parentForm;
                match->pageObjectIndex = pageObjectIndex;
                match->formObjectIndex = formObjectIndex;
                match->selectedOffset = offset;
                match->contentLength = contentLength;
                match->content = content;
                return;
            }
        }
        free(content);
        return;
    }

    if (type == FPDF_PAGEOBJ_FORM) {
        int objectCount = FPDFFormObj_CountObjects(object);
        for (int index = 0; index < objectCount; index++) {
            FPDF_PAGEOBJECT child = FPDFFormObj_GetObject(object, (unsigned long)index);
            AcrobackFindInPageObject(child,
                                     object,
                                     pageObjectIndex,
                                     (unsigned long)index,
                                     textPage,
                                     selected,
                                     selectedLength,
                                     match);
        }
    }
}

static int AcrobackTextObjectEquals(FPDF_PAGEOBJECT object,
                                    FPDF_TEXTPAGE textPage,
                                    const uint16_t *expected,
                                    size_t expectedLength) {
    unsigned long bytes = FPDFTextObj_GetText(object, textPage, NULL, 0);
    if (bytes < sizeof(uint16_t) || bytes > (unsigned long)(SIZE_MAX - sizeof(uint16_t))) return 0;

    uint16_t *actual = (uint16_t *)calloc(1, (size_t)bytes + sizeof(uint16_t));
    if (actual == NULL) return 0;
    unsigned long written = FPDFTextObj_GetText(object, textPage, (FPDF_WCHAR *)actual, bytes);
    if (written == 0 || written > bytes) {
        free(actual);
        return 0;
    }

    size_t actualLength = (size_t)written / sizeof(uint16_t);
    if (actualLength > 0 && actual[actualLength - 1] == 0) actualLength--;
    int equal = actualLength == expectedLength &&
                memcmp(actual, expected, expectedLength * sizeof(uint16_t)) == 0;
    free(actual);
    return equal;
}

static int AcrobackReplaceUsingStandardFont(FPDF_DOCUMENT document,
                                            FPDF_PAGE page,
                                            const AcrobackTextMatch *match,
                                            const uint16_t *newContent,
                                            const char *fontName,
                                            char *errorBuffer,
                                            size_t errorBufferLength) {
    if (match->parentForm != NULL) {
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "This embedded font is missing a replacement glyph inside a grouped PDF object.");
        return 0;
    }

    float fontSize = 12.0f;
    (void)FPDFTextObj_GetFontSize(match->object, &fontSize);

    FS_MATRIX matrix = {1, 0, 0, 1, 0, 0};
    if (!FPDFPageObj_GetMatrix(match->object, &matrix)) {
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "Could not preserve the position of this PDF text object.");
        return 0;
    }

    unsigned int red = 0, green = 0, blue = 0, alpha = 255;
    (void)FPDFPageObj_GetFillColor(match->object, &red, &green, &blue, &alpha);
    FPDF_TEXT_RENDERMODE renderMode = FPDFTextObj_GetTextRenderMode(match->object);

    FPDF_PAGEOBJECT replacement = FPDFPageObj_NewTextObj(document, fontName, fontSize);
    if (replacement == NULL || !FPDFText_SetText(replacement, (FPDF_WIDESTRING)newContent)) {
        if (replacement != NULL) FPDFPageObj_Destroy(replacement);
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "The replacement text could not be encoded with a fallback font.");
        return 0;
    }
    if (!FPDFPageObj_SetMatrix(replacement, &matrix)) {
        FPDFPageObj_Destroy(replacement);
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "Could not preserve the position of the replacement text.");
        return 0;
    }
    (void)FPDFPageObj_SetFillColor(replacement, red, green, blue, alpha);
    if (renderMode != FPDF_TEXTRENDERMODE_UNKNOWN) {
        (void)FPDFTextObj_SetTextRenderMode(replacement, renderMode);
    }

    float oldLeft = 0, oldBottom = 0, oldRight = 0, oldTop = 0;
    float newLeft = 0, newBottom = 0, newRight = 0, newTop = 0;
    int haveOldBounds = FPDFPageObj_GetBounds(match->object, &oldLeft, &oldBottom, &oldRight, &oldTop);
    int haveNewBounds = FPDFPageObj_GetBounds(replacement, &newLeft, &newBottom, &newRight, &newTop);
    if (haveOldBounds && haveNewBounds && newRight > newLeft && oldRight > oldLeft) {
        float scale = (oldRight - oldLeft) / (newRight - newLeft);
        if (scale < 1.0f && scale > 0.05f) {
            matrix.a *= scale;
            matrix.b *= scale;
            (void)FPDFPageObj_SetMatrix(replacement, &matrix);
        }
    }

    if (!FPDFPage_RemoveObject(page, match->object)) {
        FPDFPageObj_Destroy(replacement);
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "PDFium could not replace the text object in the page content.");
        return 0;
    }
    FPDFPageObj_Destroy(match->object);

    if (!FPDFPage_InsertObjectAtIndex(page, replacement, (size_t)match->pageObjectIndex)) {
        FPDFPageObj_Destroy(replacement);
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "PDFium could not insert the replacement text into the page.");
        return 0;
    }
    return 1;
}

int AcrobackPDFReplaceEmbeddedText(const uint8_t *inputBytes,
                                   size_t inputLength,
                                   int pageIndex,
                                   const uint16_t *selectedText,
                                   const uint16_t *replacementText,
                                   uint8_t **outputBytes,
                                   size_t *outputLength,
                                   char *errorBuffer,
                                   size_t errorBufferLength) {
    if (outputBytes != NULL) *outputBytes = NULL;
    if (outputLength != NULL) *outputLength = 0;
    if (errorBuffer != NULL && errorBufferLength > 0) errorBuffer[0] = '\0';

    if (inputBytes == NULL || inputLength == 0 || selectedText == NULL ||
        replacementText == NULL || outputBytes == NULL || outputLength == NULL) {
        AcrobackSetError(errorBuffer, errorBufferLength, "Missing PDF text replacement input.");
        return 0;
    }
    if (pageIndex < 0) {
        AcrobackSetError(errorBuffer, errorBufferLength, "Invalid PDF page index.");
        return 0;
    }

    size_t selectedLength = AcrobackUTF16Length(selectedText);
    size_t replacementLength = AcrobackUTF16Length(replacementText);
    if (selectedLength == 0 || replacementLength == 0) {
        AcrobackSetError(errorBuffer, errorBufferLength, "Selected and replacement text must not be empty.");
        return 0;
    }

    pthread_once(&g_pdfiumInitOnce, AcrobackInitializePDFium);
    pthread_mutex_lock(&g_pdfiumMutex);

    int success = 0;
    FPDF_DOCUMENT document = NULL;
    FPDF_PAGE page = NULL;
    FPDF_TEXTPAGE textPage = NULL;
    uint16_t *newContent = NULL;
    AcrobackTextMatch match = {0};
    AcrobackMemoryWriter writer = {0};

    document = FPDF_LoadMemDocument64(inputBytes, inputLength, NULL);
    if (document == NULL) {
        AcrobackSetError(errorBuffer, errorBufferLength, "PDFium could not open this PDF.");
        goto cleanup;
    }

    int pageCount = FPDF_GetPageCount(document);
    if (pageIndex >= pageCount) {
        AcrobackSetError(errorBuffer, errorBufferLength, "Selected page is outside this PDF.");
        goto cleanup;
    }

    page = FPDF_LoadPage(document, pageIndex);
    if (page == NULL) {
        AcrobackSetError(errorBuffer, errorBufferLength, "PDFium could not read the selected page.");
        goto cleanup;
    }
    textPage = FPDFText_LoadPage(page);
    if (textPage == NULL) {
        AcrobackSetError(errorBuffer, errorBufferLength, "PDFium could not read text on the selected page.");
        goto cleanup;
    }

    int objectCount = FPDFPage_CountObjects(page);
    for (int index = 0; index < objectCount; index++) {
        FPDF_PAGEOBJECT object = FPDFPage_GetObject(page, index);
        AcrobackFindInPageObject(object,
                                 NULL,
                                 index,
                                 0,
                                 textPage,
                                 selectedText,
                                 selectedLength,
                                 &match);
    }

    if (match.matches == 0) {
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "Could not map the selection to one embedded PDF text run. Select text within a single text run.");
        goto cleanup;
    }
    if (match.matches != 1) {
        AcrobackSetError(errorBuffer,
                         errorBufferLength,
                         "That text occurs more than once on this page, so the selection is ambiguous.");
        goto cleanup;
    }

    if (match.contentLength > SIZE_MAX - replacementLength - 1) {
        AcrobackSetError(errorBuffer, errorBufferLength, "Replacement text is too long.");
        goto cleanup;
    }

    size_t newLength = match.contentLength - selectedLength + replacementLength;
    newContent = (uint16_t *)calloc(newLength + 1, sizeof(uint16_t));
    if (newContent == NULL) {
        AcrobackSetError(errorBuffer, errorBufferLength, "Not enough memory to replace the selected text.");
        goto cleanup;
    }

    memcpy(newContent, match.content, match.selectedOffset * sizeof(uint16_t));
    memcpy(newContent + match.selectedOffset,
           replacementText,
           replacementLength * sizeof(uint16_t));
    size_t suffixOffset = match.selectedOffset + selectedLength;
    size_t suffixLength = match.contentLength - suffixOffset;
    memcpy(newContent + match.selectedOffset + replacementLength,
           match.content + suffixOffset,
           suffixLength * sizeof(uint16_t));

    float originalLeft = 0, originalBottom = 0, originalRight = 0, originalTop = 0;
    int hasOriginalBounds = FPDFPageObj_GetBounds(match.object,
                                                   &originalLeft,
                                                   &originalBottom,
                                                   &originalRight,
                                                   &originalTop);

    int encodedWithOriginalFont = FPDFText_SetText(match.object, (FPDF_WIDESTRING)newContent);
    if (textPage != NULL) {
        FPDFText_ClosePage(textPage);
        textPage = NULL;
    }
    if (encodedWithOriginalFont) textPage = FPDFText_LoadPage(page);
    encodedWithOriginalFont = encodedWithOriginalFont && textPage != NULL &&
        AcrobackTextObjectEquals(match.object, textPage, newContent, newLength);

    if (!encodedWithOriginalFont) {
        if (textPage != NULL) {
            FPDFText_ClosePage(textPage);
            textPage = NULL;
        }
        const char *fallbackFont = "Helvetica";
        if (!AcrobackReplaceUsingStandardFont(document,
                                              page,
                                              &match,
                                              newContent,
                                              fallbackFont,
                                              errorBuffer,
                                              errorBufferLength)) {
            goto cleanup;
        }
        textPage = FPDFText_LoadPage(page);
        if (textPage == NULL) {
            AcrobackSetError(errorBuffer,
                             errorBufferLength,
                             "PDFium could not verify the replacement text.");
            goto cleanup;
        }
        FPDF_PAGEOBJECT replacement = FPDFPage_GetObject(page, match.pageObjectIndex);
        if (replacement == NULL || !AcrobackTextObjectEquals(replacement, textPage, newContent, newLength)) {
            AcrobackSetError(errorBuffer,
                             errorBufferLength,
                             "The fallback font could not encode the replacement text.");
            goto cleanup;
        }
    } else if (hasOriginalBounds) {
        float newLeft = 0, newBottom = 0, newRight = 0, newTop = 0;
        FS_MATRIX matrix;
        if (FPDFPageObj_GetBounds(match.object, &newLeft, &newBottom, &newRight, &newTop) &&
            newRight > newLeft && originalRight > originalLeft &&
            (newRight - newLeft) > (originalRight - originalLeft) &&
            FPDFPageObj_GetMatrix(match.object, &matrix)) {
            float scale = (originalRight - originalLeft) / (newRight - newLeft);
            if (scale < 1.0f && scale > 0.05f) {
                matrix.a *= scale;
                matrix.b *= scale;
                (void)FPDFPageObj_SetMatrix(match.object, &matrix);
            }
        }
    }

    if (textPage != NULL) {
        FPDFText_ClosePage(textPage);
        textPage = NULL;
    }

    if (!FPDFPage_GenerateContent(page)) {
        AcrobackSetError(errorBuffer, errorBufferLength, "PDFium could not update the page content.");
        goto cleanup;
    }

    writer.base.version = 1;
    writer.base.WriteBlock = AcrobackWriteBlock;
    if (!FPDF_SaveAsCopy(document, &writer.base, FPDF_NO_INCREMENTAL) || writer.failed) {
        AcrobackSetError(errorBuffer, errorBufferLength, "PDFium could not save the edited PDF.");
        goto cleanup;
    }
    if (writer.length == 0) {
        AcrobackSetError(errorBuffer, errorBufferLength, "PDFium returned an empty edited PDF.");
        goto cleanup;
    }

    *outputBytes = writer.bytes;
    *outputLength = writer.length;
    writer.bytes = NULL;
    success = 1;

cleanup:
    free(newContent);
    free(match.content);
    free(writer.bytes);
    if (textPage != NULL) FPDFText_ClosePage(textPage);
    if (page != NULL) FPDF_ClosePage(page);
    if (document != NULL) FPDF_CloseDocument(document);
    pthread_mutex_unlock(&g_pdfiumMutex);
    return success;
}

void AcrobackPDFFreeBytes(uint8_t *bytes) {
    free(bytes);
}
