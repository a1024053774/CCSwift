#!/bin/bash
# Builds "Session Tree.app" into app/build without Xcode: a universal binary, the panel page,
# an Info.plist, and an ad-hoc signature of this app's own (Claude's is never touched).
# Usage: app/scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
NAME="Session Tree"
BUNDLE_ID="io.github.a1024053774.session-tree"
VERSION="0.1.0"
APP="build/$NAME.app"

OUT="$(mktemp -d "${TMPDIR:-/tmp}/sessiontree-build.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
for arch in arm64 x86_64; do
  swift build -c "$CONFIG" --triple "$arch-apple-macosx14.0" >&2
  cp "$(swift build -c "$CONFIG" --triple "$arch-apple-macosx14.0" --show-bin-path)/SessionTree" "$OUT/SessionTree-$arch"
done
lipo -create "$OUT/SessionTree-arm64" "$OUT/SessionTree-x86_64" -output "$OUT/SessionTree"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/SessionTree" "$APP/Contents/MacOS/SessionTree"
cp -R Sources/SessionTree/Web "$APP/Contents/Resources/Web"
cp ../LICENSE "$APP/Contents/Resources/LICENSE"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>SessionTree</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "$APP"
