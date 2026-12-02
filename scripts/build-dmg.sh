#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${APP_VERSION:-0.1.0}"
ARCH="$(uname -m)"
APP_NAME="Acroback"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
FRAMEWORKS_DIR="$APP_BUNDLE/Contents/Frameworks"
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"
ICON_PATH="$APP_BUNDLE/Contents/Resources/$APP_NAME.icns"
DMG_PATH="$ROOT_DIR/dist/${APP_NAME}-${VERSION}-macos-${ARCH}.dmg"

cd "$ROOT_DIR"
swift build -c release --product "$APP_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"
cp ".build/release/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
swift scripts/create-icon.swift "$ICON_PATH"

PDFIUM_FRAMEWORK="$(find "$ROOT_DIR/.build/artifacts" -type d -path '*/macos-arm64_x86_64/PDFium.framework' -print -quit)"
if [[ -z "$PDFIUM_FRAMEWORK" ]]; then
    echo "Could not find the macOS PDFium framework in SwiftPM's artifact cache." >&2
    exit 1
fi
ditto "$PDFIUM_FRAMEWORK" "$FRAMEWORKS_DIR/PDFium.framework"
cp Sources/AcrobackPDFiumBridge/LICENSE.PDFium "$RESOURCES_DIR/"
cp Sources/AcrobackPDFiumBridge/LICENSE.PDFium-XCFramework-MIT "$RESOURCES_DIR/"
cp THIRD_PARTY_NOTICES.md "$RESOURCES_DIR/"
install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Acroback</string>
    <key>CFBundleDisplayName</key><string>Acroback</string>
    <key>CFBundleIdentifier</key><string>com.acroback.pdf</string>
    <key>CFBundleIconFile</key><string>Acroback</string>
    <key>CFBundleExecutable</key><string>Acroback</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>PDF Document</string>
        <key>CFBundleTypeRole</key><string>Editor</string>
        <key>LSHandlerRank</key><string>Alternate</string>
        <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
    </dict></array>
</dict>
</plist>
PLIST

chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
codesign --force --deep --sign - "$APP_BUNDLE"
mkdir -p "$ROOT_DIR/dist"
rm -f "$DMG_PATH"
hdiutil create -volname "$APP_NAME" -srcfolder "$APP_BUNDLE" -ov -format UDZO "$DMG_PATH"
echo "Created $DMG_PATH"
