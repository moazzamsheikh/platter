"""Downloads the CC0 Poly Haven assets used by the listening room (https://polyhaven.com, CC0)."""
import json, os, sys, urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "assets")
API = "https://api.polyhaven.com/files/"
UA = {"User-Agent": "platter-render-script"}

MODELS = ["modern_wooden_cabinet", "potted_plant_02", "ceramic_vase_03", "hanging_picture_frame_02", "brass_candleholders",
          # Vintage Den
          "ClassicConsole_01", "fancy_picture_frame_01", "mantel_clock_01", "wooden_crate_02",
          # Garden Studio
          "potted_plant_01", "potted_plant_04", "fern_02", "wicker_basket_01"]
TEXTURES = ["painted_plaster_wall", "walnut_veneer", "black_walnut_veneer_01", "rough_linen", "wood_floor", "oak_veneer_01",
            "dark_paneled_wood", "quatrefoil_jacquard_fabric"]
HDRIS = ["lythwood_room", "borghese_gardens"]

def get(url, dest):
    if os.path.exists(dest) and os.path.getsize(dest) > 0:
        return
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req) as r, open(dest + ".part", "wb") as f:
        f.write(r.read())
    os.rename(dest + ".part", dest)
    print("  ", os.path.relpath(dest, ROOT))

def files(asset):
    with urllib.request.urlopen(urllib.request.Request(API + asset, headers=UA)) as r:
        return json.load(r)

for m in MODELS:
    print("model", m)
    g = files(m)["gltf"]["2k"]["gltf"]
    base = os.path.join(ROOT, "models", m)
    get(g["url"], os.path.join(base, os.path.basename(g["url"])))
    for path, inc in g.get("include", {}).items():
        get(inc["url"], os.path.join(base, path))

for t in TEXTURES:
    print("texture", t)
    d = files(t)
    for key, name in [("Diffuse", "diff"), ("nor_gl", "nor"), ("Rough", "rough")]:
        if key in d:
            get(d[key]["2k"]["jpg"]["url"], os.path.join(ROOT, "textures", t, f"{name}.jpg"))

for h in HDRIS:
    print("hdri", h)
    get(files(h)["hdri"]["2k"]["hdr"]["url"], os.path.join(ROOT, "hdri", f"{h}.hdr"))
# The garden is seen through the window, so it needs a sharp version too (110 MB).
print("hdri borghese_gardens 8k")
get(files("borghese_gardens")["hdri"]["8k"]["hdr"]["url"], os.path.join(ROOT, "hdri", "borghese_gardens_8k.hdr"))
print("done")
