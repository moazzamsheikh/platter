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

# The rendered rooms: your own render (render/render_rooms.sh) if you made one, otherwise the
# pre-rendered images from the latest GitHub release (Room.zip: Room, Room-den, Room-garden).
ROOMS_SRC="${ROOMS_SRC:-render/out/rooms}"
room_src() {   # where the packed images of a room are
  local r=$1
  for d in "$ROOMS_SRC/$r/packed" "$([ "$r" = studio ] && echo Room || echo "Room-$r")" \
           "$([ "$r" = studio ] && echo render/out/final/packed)"; do
    [ -n "$d" ] && [ -f "$d/meta.json" ] && { echo "$d"; return; }
  done
}
if [ -z "$(room_src studio)" ]; then
  echo "→ Downloading the pre-rendered rooms…"
  curl -fL --progress-bar -o build/Room.zip "https://github.com/moazzamsheikh/platter/releases/latest/download/Room.zip" \
    && unzip -qo build/Room.zip -d . && rm -f build/Room.zip || echo "  (download failed)"
fi
for r in studio garden den; do
  SRC=$(room_src $r)
  DEST="$APP/Contents/Resources/$([ "$r" = studio ] && echo Room || echo "Room-$r")"
  if [ -n "$SRC" ]; then
    mkdir -p "$DEST"
    cp "$SRC"/*.png "$SRC"/lut.bin "$SRC"/meta.json "$DEST/"
    # Small photos of the room for the Customize window, one per light.
    for m in night golden day; do
      env "$([ "$r" = studio ] && echo PLATTER_ROOM || echo "PLATTER_ROOM_$(echo $r | tr a-z A-Z)")=$DEST" ROOM=$r \
        TURNTABLE=$([ "$r" = den ] && echo vintage || ([ "$r" = garden ] && echo suitcase || echo modern)) \
        LID=102 BUTTERFLIES=$([ "$r" = garden ] && echo 1 || echo 0) W=640 H=400 \
        "$BIN" --room-snapshot "$DEST/thumb_$m.jpg" $m 2>/dev/null || true
    done
    echo "  room $r: $SRC"
  elif [ "$r" = studio ]; then
    echo "  ⚠︎ no room images (run render/render_rooms.sh first); the Room scene will be empty"
  fi
done
codesign --force --sign - "$APP"   # ad-hoc signature, fine for your own Mac

echo "→ Creating Platter.dmg…"
STAGE=build/dmg
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Platter -srcfolder "$STAGE" -ov -format UDZO build/Platter.dmg >/dev/null
rm -rf "$STAGE" build/AppIcon.iconset

echo "✓ Done: build/Platter.app and build/Platter.dmg"
