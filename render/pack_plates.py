"""
Packs Blender's render output into the files Platter loads at runtime.

  blender -b --factory-startup --python pack_plates.py -- out/final out/final/packed

Writes:
  base_<mode>.png     display image (what you see)
  light_<mode>.png    16-bit log-encoded diffuse light, cropped to the dynamic area
  gloss_<mode>.png    16-bit log-encoded reflections on the dynamic surfaces, cropped
  tint_<mode>.png     8-bit RGBA: rgb = log-encoded linear image (-12..4), a = share of light from the lamp
  uvid.png            16-bit RGB: u, v, slot id (premultiplied by coverage), cropped
  mask.png            8-bit coverage of dynamic surfaces, cropped
  click.png           8-bit ids of clickable static objects, full size
  lut.bin             64^3 RGBA8 table: log-encoded linear colour -> display colour
  meta.json
"""
import bpy, json, os, shutil, struct, sys, zlib
import numpy as np

args = sys.argv[sys.argv.index("--") + 1:]
SRC, DST = os.path.abspath(args[0]), os.path.abspath(args[1])
os.makedirs(DST, exist_ok=True)
MODES = [m for m in ["night", "golden", "day"] if os.path.exists(os.path.join(SRC, f"plate_{m}_0001.exr"))]
LOG_LO, LOG_HI = -14.0, 6.0


def load(name, channels=4):
    img = bpy.data.images.load(os.path.join(SRC, name))
    img.colorspace_settings.name = "Non-Color"
    w, h = img.size
    a = np.empty(w * h * 4, np.float32)
    img.pixels.foreach_get(a)
    return a.reshape(h, w, 4)[::-1]          # top row first


def write_png(path, arr, bits):
    """Minimal PNG writer for gray / RGB arrays of values in 0..1."""
    arr = np.clip(arr, 0, 1)
    if arr.ndim == 2:
        arr = arr[..., None]
    h, w, c = arr.shape
    ctype = {1: 0, 3: 2, 4: 6}[c]
    if bits == 16:
        data = np.round(arr * 65535).astype(">u2")
    else:
        data = np.round(arr * 255).astype(np.uint8)
    rows = data.reshape(h, -1).view(np.uint8).reshape(h, -1)
    raw = np.concatenate([np.zeros((h, 1), np.uint8), rows], axis=1).tobytes()
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, bits, ctype, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(raw, 9)))
        f.write(chunk(b"IEND", b""))


def log_encode(v):
    return (np.log2(np.maximum(v, 2.0 ** LOG_LO)) - LOG_LO) / (LOG_HI - LOG_LO)


dyn = load("dyn_0001.exr")
mask = dyn[..., 3]
H, W = mask.shape
ys, xs = np.nonzero(mask > 0.001)
x0, x1 = max(0, xs.min() - 2), min(W, xs.max() + 3)
y0, y1 = max(0, ys.min() - 2), min(H, ys.max() + 3)
crop = (slice(y0, y1), slice(x0, x1))
# Renders made before the slot-name fix tagged the now-playing sleeve with 0.314 (its size) instead of 2.
ids = dyn[..., 2] / np.maximum(mask, 1e-6) * 255
bad = np.abs(ids - 0.314) < 0.05
dyn[..., 2][bad] = mask[bad] * 2 / 255
write_png(os.path.join(DST, "uvid.png"), dyn[crop][..., :3], 16)
write_png(os.path.join(DST, "mask.png"), mask[crop], 8)
click = load("click_0001.exr")[..., 0]
write_png(os.path.join(DST, "click.png"), click, 8)   # stored as id/255 already

for m in MODES:
    plate = load(f"plate_{m}_0001.exr")[..., :3]
    light = load(f"light_{m}_0001.exr")[..., :3]
    gloss = np.maximum(plate - light, 0)
    # Diffuse light is smooth, so half resolution is plenty (the app samples it with normalised coordinates).
    lc = light[crop]
    lc = lc[: lc.shape[0] // 2 * 2, : lc.shape[1] // 2 * 2]
    lc = lc.reshape(lc.shape[0] // 2, 2, lc.shape[1] // 2, 2, 3).mean(axis=(1, 3))
    write_png(os.path.join(DST, f"light_{m}.png"), log_encode(lc), 16)
    write_png(os.path.join(DST, f"gloss_{m}.png"), log_encode(gloss[crop]), 16)
    shutil.copy(os.path.join(SRC, f"preview_{m}.png"), os.path.join(DST, f"base_{m}.png"))
    # Full-frame data for recolouring the lamp: rgb = linear image (8-bit log, -12..4), a = lamp's share.
    lamp_path = os.path.join(SRC, f"lamp_{m}_0001.exr")
    lamp = load(f"lamp_{m}_0001.exr")[..., :3] if os.path.exists(lamp_path) else np.zeros_like(plate)
    lum = lambda c: c[..., 0] * 0.2126 + c[..., 1] * 0.7152 + c[..., 2] * 0.0722
    share = np.clip(lum(np.maximum(lamp, 0)) / np.maximum(lum(plate), 1e-6), 0, 1)
    enc = np.clip((np.log2(np.maximum(plate, 2.0 ** -12)) + 12.0) / 16.0, 0, 1)
    write_png(os.path.join(DST, f"tint_{m}.png"), np.concatenate([enc, share[..., None]], axis=2), 8)

lut = load("lut.png")                       # 512x512, top row first
N = 64
table = np.zeros((N, N, N, 4), np.uint8)    # [b][g][r]
for b in range(N):
    tx, ty = b % 8, b // 8
    # Blender's pixel rows count from the bottom; we flipped the image, so undo that here.
    tile = lut[::-1][ty * N:(ty + 1) * N, tx * N:(tx + 1) * N]   # [g][r]
    table[b] = np.round(np.clip(tile, 0, 1) * 255).astype(np.uint8)
table[..., 3] = 255
table.tofile(os.path.join(DST, "lut.bin"))

# Check: the LUT applied to the linear plate should reproduce Blender's own image.
for m in MODES:
    plate = load(f"plate_{m}_0001.exr")[..., :3]
    k = np.clip((np.log2(np.maximum(plate, 1e-7)) + 12.0) / 16.0, 0, 1) * (N - 1)
    idx = np.round(k).astype(int)
    approx = table[idx[..., 2], idx[..., 1], idx[..., 0], :3].astype(np.float32) / 255
    ref = load(f"preview_{m}.png")[..., :3]
    print("LUT check", m, "mean abs error", float(np.abs(approx - ref).mean()))

# ---------------------------------------------------------------- patches, sprites and camera geometry
geo_files = sorted(f for f in os.listdir(SRC) if f.startswith("geometry_") and f.endswith(".json"))
geometry = json.load(open(os.path.join(SRC, geo_files[0]))) if geo_files else None
# Jobs can be rendered in separate runs: gather what every mode's file knows.
for f in geo_files[1:]:
    g = json.load(open(os.path.join(SRC, f)))
    for k in ("styles", "perches", "layers", "sprites"):
        geometry[k] = {**(g.get(k) or {}), **(geometry.get(k) or {})}
layers_meta, sprites_meta = {}, {}

def lum(c):
    return c[..., 0] * 0.2126 + c[..., 1] * 0.7152 + c[..., 2] * 0.0722

if geometry:
    for name, info in geometry["layers"].items():
        modes = [m for m in MODES if os.path.exists(os.path.join(SRC, f"{name}_plate_{m}_0001.exr"))]
        if not modes:
            continue
        d = load(f"{name}_dyn_0001.exr")
        write_png(os.path.join(DST, f"{name}_uvid.png"), d[..., :3], 16)
        write_png(os.path.join(DST, f"{name}_mask.png"), d[..., 3], 8)
        write_png(os.path.join(DST, f"{name}_click.png"), load(f"{name}_click_0001.exr")[..., 0], 8)
        for m in modes:
            plate = load(f"{name}_plate_{m}_0001.exr")[..., :3]
            light = load(f"{name}_light_{m}_0001.exr")[..., :3]
            lamp = load(f"{name}_lamp_{m}_0001.exr")[..., :3]
            write_png(os.path.join(DST, f"{name}_light_{m}.png"), log_encode(light), 16)
            # Surfaces rendered in a colour (not white) reflect light x colour; the rest is reflection.
            albedo = np.ones_like(light)
            ids = np.round(d[..., 2] / np.maximum(d[..., 3], 1e-6) * 255)
            for k, col in (geometry.get("albedo") or {}).items():
                albedo[(ids == int(k)) & (d[..., 3] > 0.01)] = col
            write_png(os.path.join(DST, f"{name}_gloss_{m}.png"), log_encode(np.maximum(plate - light * albedo, 0)), 16)
            share = np.clip(lum(np.maximum(lamp, 0)) / np.maximum(lum(plate), 1e-6), 0, 1)
            enc = np.clip((np.log2(np.maximum(plate, 2.0 ** -12)) + 12.0) / 16.0, 0, 1)
            write_png(os.path.join(DST, f"{name}_tint_{m}.png"), np.concatenate([enc, share[..., None]], axis=2), 8)
            shutil.copy(os.path.join(SRC, f"{name}_preview_{m}.png"), os.path.join(DST, f"{name}_base_{m}.png"))
        h, w = d.shape[:2]
        layers_meta[name] = dict(info, width=int(w), height=int(h), modes=modes)

    for name, info in geometry["sprites"].items():
        modes = [m for m in MODES if os.path.exists(os.path.join(SRC, f"{name}_with_{m}_0001.exr"))]
        if not modes:
            continue
        a = np.clip(load(f"{name}_alpha_0001.exr")[..., 0], 0, 1)
        h, w = a.shape
        # Fade the shadow out towards the crop's edges so it never ends in a visible line.
        yy, xx = np.mgrid[0:h, 0:w]
        edge = np.minimum(np.minimum(xx, w - 1 - xx) / (0.08 * w), np.minimum(yy, h - 1 - yy) / (0.08 * h))
        edge = np.clip(edge, 0, 1)
        for m in modes:
            withA = np.maximum(load(f"{name}_with_{m}_0001.exr")[..., :3], 0)
            without = np.maximum(load(f"{name}_without_{m}_0001.exr")[..., :3], 0)
            lamp = np.maximum(load(f"{name}_with_lamp_{m}_0001.exr")[..., :3], 0)
            # Shadow (and reflection) of the arm on what's behind it: a ratio of light, measured off the arm
            # and spread into the arm's own pixels so its edges can be separated cleanly.
            s = np.clip(lum(withA) / np.maximum(lum(without), 1e-5), 0, 2)
            known = a < 0.02
            s[~known] = 1
            for _ in range(24):
                if known.all():
                    break
                acc = np.zeros_like(s); cnt = np.zeros_like(s)
                for dy, dx in ((0, 1), (0, -1), (1, 0), (-1, 0)):
                    acc += np.roll(np.where(known, s, 0), (dy, dx), (0, 1))
                    cnt += np.roll(known.astype(float), (dy, dx), (0, 1))
                grow = (~known) & (cnt > 0)
                s[grow] = acc[grow] / cnt[grow]
                known = known | grow
            s = 1 + (s - 1) * edge
            # The arm's own colour, with the background behind its soft edges taken out.
            col = (withA - (1 - a)[..., None] * without * s[..., None]) / np.maximum(a, 1e-3)[..., None]
            col = np.where((a > 0.004)[..., None], np.maximum(col, 0), 0)
            share = np.clip(lum(lamp) / np.maximum(lum(withA), 1e-6), 0, 1)
            write_png(os.path.join(DST, f"{name}_color_{m}.png"), log_encode(col), 16)
            write_png(os.path.join(DST, f"{name}_as_{m}.png"), np.stack([a, share, s / 2], axis=2), 8)
            print("sprite", name, m, "shadow min", float(s.min()), "median", float(np.median(s)))
        sprites_meta[name] = dict(info, width=int(w), height=int(h), modes=modes)


meta = {
    "width": int(W), "height": int(H),
    "crop": [int(x0), int(y0), int(x1 - x0), int(y1 - y0)],
    "log": [LOG_LO, LOG_HI],
    "lut": {"size": N, "lo": -12.0, "hi": 4.0},
    "modes": MODES,
    "layers": layers_meta,
    "sprites": sprites_meta,
    "geometry": {k: geometry.get(k) for k in ("P", "turntable", "arm", "styles", "perches")} if geometry else None,
}
json.dump(meta, open(os.path.join(DST, "meta.json"), "w"), indent=2)
print("PACKED", meta)
