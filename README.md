# Acroback

Acroback is a native macOS PDF workspace built with SwiftUI, AppKit, and PDFKit.

## Current features

- Open and save PDF documents.
- View pages continuously with a selectable thumbnail sidebar.
- Append pages from one or more PDF files, remove a page, reorder pages, and rotate a page.
- Export all pages or the selected page as PNG, JPEG, or TIFF at a chosen DPI. JPEG quality is adjustable.
- Add editable text annotations and place image annotations; select, nudge, and remove annotations, then undo edits.
- Keep a visible recent edit history and restore the document to the state before the last action.
- macOS menu shortcuts for opening, saving, and undoing.
- A custom abstract monochrome ribbon icon with a red accent is embedded in the app bundle included in the DMG.

## PDF editing limits

The current editor handles page structure and PDF annotations. PDFKit does not expose APIs for directly rewriting existing PDF text runs or repositioning embedded image objects, so Acroback does not claim to edit those existing objects yet. Text and images added by Acroback are movable annotations. Existing annotations can be selected, nudged, and removed.

## Build locally

Requires macOS 14 or later and Swift 6. Run:

```sh
swift build
```

To package a locally signed app bundle and compressed DMG:

```sh
./scripts/build-dmg.sh
```

The app and DMG are written to `dist/`. The DMG is ad-hoc signed for local use; it is not notarized for Gatekeeper distribution.

## GitHub Release packaging

Pushing a version tag such as `v0.1.0` triggers `.github/workflows/release.yml`. The macOS runner builds the app and DMG, creates a GitHub Release with generated notes, and attaches the DMG. The workflow requests `contents: write` for this release step.
