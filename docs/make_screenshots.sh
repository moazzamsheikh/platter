#!/bin/bash
# Re-creates the README images from the packed rooms with invented sample albums.
#   docs/make_screenshots.sh [rooms folder, default render/out/rooms]
set -euo pipefail
cd "$(dirname "$0")/.."
R="${1:-render/out/rooms}"
export PLATTER_ROOM="$R/studio/packed" PLATTER_ROOM_DEN="$R/den/packed" PLATTER_ROOM_GARDEN="$R/garden/packed"
BIN=.build/release/Platter
OUT=docs/images
TMP=$(mktemp -d)
shot() { W=${W:-2400} H=${H:-1500} "$BIN" --room-snapshot "$TMP/$1.png" "$2"; }
jpg() { sips -s format jpeg -s formatOptions 82 -Z "$3" "$1" --out "$OUT/$2" >/dev/null; }

MOOD=vivid COVER=1 shot hero night;      jpg "$TMP/hero.png" hero.jpg 2400
MOOD=off COVER=3 shot golden golden;     jpg "$TMP/golden.png" golden.jpg 1400
MOOD=off COVER=3 shot day day;           jpg "$TMP/day.png" day.jpg 1400
ROOM=den TURNTABLE=vintage FLOWERS=rose OUTFIT=bowtie MOOD=off COVER=2 shot room_den golden
jpg "$TMP/room_den.png" room_den.jpg 1400
ROOM=garden TURNTABLE=suitcase LID=102 BUTTERFLIES=1 FLOWERS=tulip OUTFIT=none MOOD=off COVER=0 shot room_garden day
jpg "$TMP/room_garden.png" room_garden.jpg 1400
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

# Options: every turntable, bouquet and outfit, cropped from full-size stills of the studio at golden hour.
crop() {   # crop <png> <layer prefix> <name> <aspect w/h> <margin>
  python3 - "$PLATTER_ROOM/meta.json" "$2" "$5" "$4" <<'PY' > "$TMP/box"
import json, sys
m = json.load(open(sys.argv[1])); prefix, margin, aspect = sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
rs = [v["rect"] for k, v in m["layers"].items() if k.startswith(prefix)]
x0 = min(r[0] for r in rs); y0 = min(r[1] for r in rs)
x1 = max(r[0] + r[2] for r in rs); y1 = max(r[1] + r[3] for r in rs)
W, H = m["width"], m["height"]
cx, cy = (x0 + x1) / 2 * W, (y0 + y1) / 2 * H
w = (x1 - x0) * W * (1 - 2 * margin); h = (y1 - y0) * H * (1 - 2 * margin)
w = max(w, h * aspect); h = w / aspect
print(int(h), int(w), int(cy - h / 2), int(cx - w / 2))
PY
  read -r h w y x < "$TMP/box"
  sips -c "$h" "$w" --cropOffset "$y" "$x" "$1" --out "$TMP/opt_$3.png" >/dev/null
}
for t in modern suitcase vintage; do
  TURNTABLE=$t LID=102 ARM=rest MOOD=off COVER=1 W=3584 H=2240 shot "tt_$t" golden
  crop "$TMP/tt_$t.png" tt_ "tt_$t" 1.35 0.12
done
for f in sunflower tulip lily rose; do
  FLOWERS=$f OUTFIT=headphones MOOD=off W=3584 H=2240 shot "vase_$f" golden
  crop "$TMP/vase_$f.png" vase_ "vase_$f" 0.8 0.08
done
for o in headphones beanie bowtie sunglasses; do
  OUTFIT=$o BEAR=happy MOOD=off W=3584 H=2240 shot "bear_$o" golden
  crop "$TMP/bear_$o.png" bear_ "bear_$o" 0.8 0.1
done
swift - "$TMP" <<'SWIFT'
import AppKit
let dir = CommandLine.arguments[1]
let rows: [[(String, String)]] = [
    [("tt_modern", "Modern"), ("tt_suitcase", "Suitcase"), ("tt_vintage", "Vintage")],
    [("vase_sunflower", "Sunflowers"), ("vase_tulip", "Tulips"), ("vase_lily", "Lilies"), ("vase_rose", "Roses"),
     ("bear_headphones", "Headphones"), ("bear_beanie", "Beanie"), ("bear_bowtie", "Bow tie"), ("bear_sunglasses", "Sunglasses")],
]
let W: CGFloat = 2000, gap: CGFloat = 16, label: CGFloat = 46
var heights: [CGFloat] = []
for row in rows {
    let aspects = row.map { r -> CGFloat in let i = NSImage(contentsOfFile: "\(dir)/opt_\(r.0).png")!; return i.size.width / i.size.height }
    heights.append((W - gap * CGFloat(row.count + 1)) / aspects.reduce(0, +))
}
let H = heights.reduce(0, +) + (label + gap) * CGFloat(rows.count) + gap
let out = NSImage(size: NSSize(width: W, height: H))
out.lockFocus()
NSColor(calibratedWhite: 0.08, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
var y = H - gap
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .medium),
                                            .foregroundColor: NSColor(calibratedWhite: 0.85, alpha: 1)]
for (row, h) in zip(rows, heights) {
    y -= h
    var x = gap
    for (name, title) in row {
        let img = NSImage(contentsOfFile: "\(dir)/opt_\(name).png")!
        let w = h * img.size.width / img.size.height
        let rect = NSRect(x: x, y: y, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).addClip()
        img.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        let s = NSAttributedString(string: title, attributes: attrs)
        s.draw(at: NSPoint(x: x + (w - s.size().width) / 2, y: y - 34))
        x += w + gap
    }
    y -= label + gap
}
out.unlockFocus()
let rep = NSBitmapImageRep(data: out.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/options.png"))
SWIFT
jpg "$TMP/options.png" options.jpg 2000
FOCUS=2 "$BIN" --crate-snapshot "$TMP/crate.png"; jpg "$TMP/crate.png" crate.jpg 1600
rm -rf "$TMP"
