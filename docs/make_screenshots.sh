#!/bin/bash
# Re-creates the README images from the packed room with invented sample albums.
#   docs/make_screenshots.sh [path/to/packed]
set -euo pipefail
cd "$(dirname "$0")/.."
export PLATTER_ROOM="${1:-render/out/final/packed}"
BIN=.build/release/Platter
OUT=docs/images
TMP=$(mktemp -d)
shot() { W=${W:-2400} H=${H:-1500} "$BIN" --room-snapshot "$TMP/$1.png" "$2"; }
jpg() { sips -s format jpeg -s formatOptions 82 -Z "$3" "$1" --out "$OUT/$2" >/dev/null; }

MOOD=vivid COVER=1 shot hero night;      jpg "$TMP/hero.png" hero.jpg 2400
MOOD=off COVER=3 shot golden golden;     jpg "$TMP/golden.png" golden.jpg 1400
MOOD=off COVER=3 shot day day;           jpg "$TMP/day.png" day.jpg 1400
for c in 0 4 5; do MOOD=vivid COVER=$c W=1600 H=1000 shot "m$c" night; done
# Three moods side by side (left, middle and right thirds of each frame).
swift - "$TMP" <<'SWIFT'
import AppKit
let dir = CommandLine.arguments[1]
let imgs = ["m0", "m4", "m5"].map { NSImage(contentsOfFile: "\(dir)/\($0).png")! }
let w: CGFloat = 1600, h: CGFloat = 1000, part = w / 3
let out = NSImage(size: NSSize(width: w, height: h))
out.lockFocus()
for (i, img) in imgs.enumerated() {
    img.draw(in: NSRect(x: CGFloat(i) * part, y: 0, width: part, height: h),
             from: NSRect(x: w * 0.55, y: 0, width: part, height: h), operation: .copy, fraction: 1)
    NSColor.black.setFill(); NSRect(x: CGFloat(i) * part - 2, y: 0, width: 4, height: h).fill()
}
out.unlockFocus()
let rep = NSBitmapImageRep(data: out.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/moods.png"))
SWIFT
jpg "$TMP/moods.png" moods.jpg 1600
# Turntable close-up at full resolution.
MOOD=off COVER=1 W=3584 H=2240 shot full night
sips -c 760 1520 --cropOffset 1180 1060 "$TMP/full.png" --out "$TMP/detail.png" >/dev/null
jpg "$TMP/detail.png" detail.jpg 1600
FOCUS=2 "$BIN" --crate-snapshot "$TMP/crate.png"; jpg "$TMP/crate.png" crate.jpg 1600
rm -rf "$TMP"
ls -la "$OUT"
