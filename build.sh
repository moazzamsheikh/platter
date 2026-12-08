#!/bin/bash
# Builds Platter.app and Platter.dmg into ./build
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Platter.app
echo "→ Compiling…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Platter"
if [ "${UNIVERSAL:-0}" = "1" ]; then
  # One app for Intel and Apple silicon.
  HOST=$(uname -m)
  OTHER=$([ "$HOST" = "arm64" ] && echo x86_64 || echo arm64)
  echo "→ Compiling for $OTHER too…"
  swift build -c release --triple "$OTHER-apple-macosx14.0"
  mkdir -p build-universal
  lipo -create "$BIN" ".build/$OTHER-apple-macosx/release/Platter" -output build-universal/Platter
  BIN="$PWD/build-universal/Platter"
fi

echo "→ Making the app icon…"
rm -rf build && mkdir -p build
"$BIN" --icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns

echo "→ Assembling Platter.app…"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Platter"
cp Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# The rendered room: your own render (render/render_all.sh + render/pack_plates.py) if you made one,
# otherwise the pre-rendered images from the latest GitHub release.
ROOM="${ROOM:-render/out/final/packed}"
if [ ! -f "$ROOM/meta.json" ]; then
  ROOM=Room
  if [ ! -f "$ROOM/meta.json" ]; then
    echo "→ Downloading the pre-rendered room…"
    curl -fL --progress-bar -o build/Room.zip "https://github.com/moazzamsheikh/platter/releases/latest/download/Room.zip" \
      && unzip -qo build/Room.zip -d . && rm -f build/Room.zip || echo "  (download failed)"
  fi
fi
if [ -f "$ROOM/meta.json" ]; then
  mkdir -p "$APP/Contents/Resources/Room"
  cp "$ROOM"/*.png "$ROOM"/lut.bin "$ROOM"/meta.json "$APP/Contents/Resources/Room/"
  echo "  room images: $ROOM"
else
  echo "  ⚠︎ no room images in $ROOM (run render/render_all.sh first); the Room scene will be empty"
fi
codesign --force --sign - "$APP"   # ad-hoc signature, fine for your own Mac

echo "→ Creating Platter.dmg…"
STAGE=build/dmg
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Platter -srcfolder "$STAGE" -ov -format UDZO build/Platter.dmg >/dev/null
rm -rf "$STAGE" build/AppIcon.iconset

echo "✓ Done: build/Platter.app and build/Platter.dmg"
