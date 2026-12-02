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
- Keep a visible recent edit history and restore the document to the state before the last action.
- macOS menu shortcuts for opening, saving, saving a copy, and undoing.
- An abstract black line-stack mark is authored as SVG and embedded in the app bundle included in the DMG.

## PDF editing limits

Embedded text replacement currently supports a unique selection within one PDF text run. It changes the PDF page content, but it does not reflow surrounding paragraphs; replacements may need to fit the original line. If a subset font lacks the replacement characters, Acroback uses Helvetica at the original text object's position, size, and color. Embedded image objects cannot yet be moved. Text and images added by Acroback are movable annotations.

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
