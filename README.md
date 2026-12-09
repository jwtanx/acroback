# Acroback

Acroback is a native macOS PDF workspace built with SwiftUI, AppKit, and PDFKit.

## Current features

- Open and save PDF documents.
- View pages continuously with a selectable thumbnail sidebar.
- Append pages from one or more PDF files, remove a page, reorder pages, and rotate a page.
- Export all pages or the selected page as PNG, JPEG, or TIFF at a chosen DPI. JPEG quality is adjustable.
- Save a separate PDF copy with Save As, leaving the source document unchanged.
- Add editable text annotations with font family, size, weight, slant, and color controls; drag text and image annotations to reposition them, then undo edits.
- Draw and place visual signature stamps; save signatures locally on this Mac for reuse and remove saved signatures from the picker.
- Replace selected embedded PDF text in its existing text object while retaining its position and formatting where the embedded font supports the replacement.
- Run offline OCR on every page, export recognized text, or save a separate searchable PDF with invisible selectable text.
- Add standard PDF sticky-note comments, highlights, underlines, and strikethroughs; edit comments and undo comment changes.
- Create standard PDF text fields and checkboxes by dragging on a page, fill supported existing fields directly in the viewer, and review the document's form fields.
- Mark rectangular regions for permanent redaction and create sanitized copies that rebuild each page from lossless raster pixels, removing the original PDF objects and metadata.
- Convert PDF pages to PNG/JPEG/TIFF, combine images into a PDF, convert plain text or RTF to PDF, and export embedded PDF text as TXT or RTF.
- Convert DOC/DOCX/ODT, XLS/XLSX/ODS, and PPT/PPTX/ODP files to PDF, and convert PDF to DOCX, XLSX, or PPTX when LibreOffice is installed.
- Compress a copy by optimizing embedded images or rasterizing pages, with output byte counts and clear loss warnings.
- Compare two PDFs by selectable page text and show changed, added, and removed pages with word differences.
- Password-protect a separate PDF copy and clear standard document metadata into another copy.
- Keep a visible recent edit history and restore the document to the state before the last action.
- macOS menu shortcuts for opening, saving, saving a copy, and undoing.
- An abstract black line-stack mark is authored as SVG and embedded in the app bundle included in the DMG.

## PDF editing limits

Embedded text replacement currently supports a unique selection within one PDF text run. It changes the PDF page content, but it does not reflow surrounding paragraphs; replacements may need to fit the original line. If a subset font lacks the replacement characters, Acroback uses Helvetica at the original text object's position, size, and color. Embedded image objects cannot yet be moved. Text and images added by Acroback are movable annotations.

Redacted and sanitized copies are rebuilt as lossless page images at 300 DPI. This permanently covers marked pixels and strips underlying text, links, comments, forms, attachments, and document metadata from the new file. Those pages are no longer searchable or selectable, and the source PDF remains unchanged. Form creation currently supports text fields and checkboxes; scripted calculations, validation, and submission workflows are not implemented.

Office conversion requires LibreOffice installed separately; Acroback does not bundle it. Office-to-PDF and PDF-to-DOCX layout may shift. PDF-to-XLSX exports one extracted-text row per page rather than reconstructing tables. PDF-to-PPTX makes one full-page image slide per PDF page, so those slides are not editable. OCR should be run before converting scanned pages to editable Word text.

PDF comparison detects selectable text changes only; it does not compare visual layout, image changes, or annotation appearance. Image optimization may recompress or downsample images. Raster compression converts each page to a JPEG, removing selectable text and interactive form, link, and comment objects. Password protection currently applies passwords without restricting print, copy, or editing permissions. Metadata clearing removes standard title, author, subject, and keyword fields; it is not full sanitization or redaction and does not remove attachments, scripts, or hidden page content.

## Build locally

Requires macOS 14 or later and Swift 6. The PDFium framework is fetched by Swift Package Manager and bundled into the app. Run:

```sh
swift build
```

To package a locally signed app bundle and compressed DMG:

```sh
./scripts/build-dmg.sh
```

The app and DMG are written to `dist/`. The DMG is ad-hoc signed for local use; it is not notarized for Gatekeeper distribution. PDFium's BSD license and the XCFramework's MIT license are included in the app bundle.

## GitHub Release packaging

Pushing a version tag such as `v0.1.0` triggers `.github/workflows/release.yml`. The macOS runner builds the app and DMG, creates a GitHub Release with generated notes, and attaches the DMG. The workflow requests `contents: write` for this release step.
