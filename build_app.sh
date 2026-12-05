#!/bin/zsh
# Builds ChiikawaDesktop.app for macOS.
#
#   ./build_app.sh                 # universal app (Apple Silicon + Intel) next to this script
#   ARCHS=arm64 ./build_app.sh     # single architecture (faster local builds)
#
# Optional env: APP_BUNDLE (output path), MIN_MACOS (default 13.0), APP_VERSION.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="${APP_BUNDLE:-$PROJECT_DIR/ChiikawaDesktop.app}"
MIN_MACOS="${MIN_MACOS:-13.0}"
ARCH_LIST=(${=ARCHS:-arm64 x86_64})
APP_VERSION="${APP_VERSION:-$(tr -d '[:space:]' < "$PROJECT_DIR/VERSION" 2>/dev/null || echo 0.0.0)}"
BUILD_DIR="$PROJECT_DIR/.build/app"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

SLICES=()
for arch in "${ARCH_LIST[@]}"; do
  echo "🔨 Compiling ChiikawaDesktop $APP_VERSION ($arch, macOS $MIN_MACOS+, -O)..."
  swiftc \
    -module-cache-path "$BUILD_DIR/module-cache-$arch" \
    -target "$arch-apple-macosx$MIN_MACOS" \
    -O \
    "$PROJECT_DIR"/Sources/ChiikawaDesktop/*.swift \
    -o "$BUILD_DIR/ChiikawaDesktop-$arch"
  SLICES+=("$BUILD_DIR/ChiikawaDesktop-$arch")
done

if (( ${#SLICES[@]} > 1 )); then
  lipo -create -output "$BUILD_DIR/ChiikawaDesktop" "${SLICES[@]}"
else
  cp "${SLICES[1]}" "$BUILD_DIR/ChiikawaDesktop"
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/ChiikawaDesktop" "$APP_BUNDLE/Contents/MacOS/ChiikawaDesktop"
cp -R "$PROJECT_DIR/spec" "$APP_BUNDLE/Contents/Resources/spec"
if [ -d "$PROJECT_DIR/integrations" ]; then
  rsync -a --exclude='.DS_Store' --exclude='__pycache__' "$PROJECT_DIR/integrations/" "$APP_BUNDLE/Contents/Resources/integrations/"
fi
rsync -a \
  --exclude='.DS_Store' \
  --exclude='.gitkeep' \
  --exclude='_source_sheets' \
  --exclude='_sprite_gen' \
  --exclude='base.png' \
  --exclude='*.mp4' \
  "$PROJECT_DIR/assets/" "$APP_BUNDLE/Contents/Resources/assets/"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>ChiikawaDesktop</string>
    <key>CFBundleIdentifier</key>
    <string>com.chiikawa.desktop</string>
    <key>CFBundleName</key>
    <string>ChiikawaDesktop</string>
    <key>CFBundleDisplayName</key>
    <string>ChiikawaDesktop</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Remove quarantine/provenance attributes and apply a stable ad-hoc code signature
# (required for arm64 code; keeps the bundle identity stable for macOS permissions).
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - --identifier "com.chiikawa.desktop" "$APP_BUNDLE"

echo "✅ Built $APP_BUNDLE ($(lipo -archs "$APP_BUNDLE/Contents/MacOS/ChiikawaDesktop"))"
