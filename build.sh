#!/bin/zsh
# Builds build/LaxWall.app with Command Line Tools only (no Xcode needed).
set -euo pipefail
cd "${0:A:h}"

if [[ -L build ]]; then
    echo "Expected a local build directory" >&2
    exit 1
fi
mkdir -p build
WORK=$(mktemp -d build/.LaxWall.XXXXXXXX)
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/LaxWall.app"
BIN=$APP/Contents/MacOS/LaxWall
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

arch="${LAXWALL_ARCH:-$(uname -m)}"
case "$arch" in
    arm64|x86_64) ;;
    *) echo "Use arm64 or x86_64" >&2; exit 1 ;;
esac
swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" \
  -o "$BIN" Sources/*.swift

ICONSET="$WORK/LaxWall.iconset"
mkdir -p "$ICONSET"
swift Tools/AppIcon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/LaxWall.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>LaxWall</string>
  <key>CFBundleDisplayName</key><string>LaxWall</string>
  <key>CFBundleIdentifier</key><string>com.laxoniix.laxwall</string>
  <key>CFBundleExecutable</key><string>LaxWall</string>
  <key>CFBundleIconFile</key><string>LaxWall</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.1</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>laxoniix</string>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist"
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict "$APP"

dest=build/LaxWall.app
if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ -L "$dest" || "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist" 2>/dev/null)" != com.laxoniix.laxwall ]]; then
        echo "Refusing to replace an unrecognized app" >&2
        exit 1
    fi
    mv "$dest" "$WORK/previous.app"
fi
if ! mv "$APP" "$dest"; then
    [[ ! -d "$WORK/previous.app" ]] || mv "$WORK/previous.app" "$dest"
    exit 1
fi
echo "Built $dest"
