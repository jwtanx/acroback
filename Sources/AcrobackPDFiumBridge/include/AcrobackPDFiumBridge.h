#ifndef ACROBACK_PDFIUM_BRIDGE_H
#define ACROBACK_PDFIUM_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Replaces one occurrence of selectedText in a unique PDF text object on the
// requested page. The replacement retains the original text object's font,
// color, transform, and content-stream position.
//
// Returns 1 on success and 0 on failure. On success, outputBytes is owned by
// the caller and must be released with AcrobackPDFFreeBytes().
int AcrobackPDFReplaceEmbeddedText(
    const uint8_t *inputBytes,
    size_t inputLength,
    int pageIndex,
    const uint16_t *selectedText,
    const uint16_t *replacementText,
    uint8_t **outputBytes,
    size_t *outputLength,
    char *errorBuffer,
    size_t errorBufferLength
);

void AcrobackPDFFreeBytes(uint8_t *bytes);

#ifdef __cplusplus
}
#endif

#endif
