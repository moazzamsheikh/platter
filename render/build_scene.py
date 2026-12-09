"""
Builds the Platter listening room in Blender and path-traces it with Cycles.

  blender -b --factory-startup --python build_scene.py -- --mode night --res 800 --samples 32 --out out/preview
  blender -b --factory-startup --python build_scene.py -- --mode night --res 2560 --samples 384 --out out/final --passes
  blender -b --factory-startup --python build_scene.py -- --lut --out out/final

Every surface the app changes at runtime (record label, covers, the now-playing card, record spines)
is rendered white and tagged with an AOV holding its UV coordinates and a slot id. The app maps the
real album art into those slots, lit by the rendered diffuse light, so it sits in the photo naturally.
"""
import bpy, bmesh, math, os, sys, random
from mathutils import Vector

ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
def arg(name, default=None):
    return ARGS[ARGS.index(name) + 1] if name in ARGS else default

MODE = arg("--mode", "night")
RES = int(arg("--res", "800"))
SAMPLES = int(arg("--samples", "32"))
OUT = os.path.abspath(arg("--out", "out/preview"))
PASSES = "--passes" in ARGS
LUT = "--lut" in ARGS
ROOM = arg("--room", "studio")          # studio | den | garden (rooms.py re-dresses the studio)
SAVE_BLEND = "--blend" in ARGS
HERE = os.path.dirname(os.path.abspath(__file__))
A = os.path.join(HERE, "assets")

# Dynamic slot ids (must match the app: RoomPlate.swift)
LABEL, NP_SLEEVE, CARD = 1, 2, 3
FACE = [10, 11]
STACK = [13, 14, 15]
SPINES = list(range(20, 56))          # 36 shelf spines
CLICK_TURNTABLE, CLICK_LAMP, CLICK_SHELF = 1, 2, 3

EXPOSURE = {"night": 1.5, "golden": 0.4, "day": -0.2}
LOOK = "AgX - Medium High Contrast"

os.makedirs(OUT, exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
random.seed(4)

# ----------------------------------------------------------------------------- materials

def principled(name, color=(0.8, 0.8, 0.8), rough=0.5, metal=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    return m

def node(m, kind, **kw):
    n = m.node_tree.nodes.new(kind)
    for k, v in kw.items():
        setattr(n, k, v)
    return n

def link(m, a, b):
    m.node_tree.links.new(a, b)

def textured(name, folder, scale=1.0, tint=(1, 1, 1), rough_mul=1.0, normal=0.35, box=True, rot=0.0):
    """Poly Haven PBR texture set, box-projected in object space so it works on any mesh."""
    m = principled(name)
    b = m.node_tree.nodes["Principled BSDF"]
    tc = node(m, "ShaderNodeTexCoord")
    mp = node(m, "ShaderNodeMapping")
    mp.inputs["Scale"].default_value = (scale, scale, scale)
    mp.inputs["Rotation"].default_value = (0, 0, rot)
    link(m, tc.outputs["Object" if box else "UV"], mp.inputs["Vector"])
    def img(file, noncolor=False):
        t = node(m, "ShaderNodeTexImage")
        t.image = bpy.data.images.load(os.path.join(A, "textures", folder, file), check_existing=True)
        if noncolor:
            t.image.colorspace_settings.name = "Non-Color"
        if box:
            t.projection = "BOX"
            t.projection_blend = 0.25
        link(m, mp.outputs["Vector"], t.inputs["Vector"])
        return t
    d = img("diff.jpg")
    mix = node(m, "ShaderNodeMix", data_type="RGBA", blend_type="MULTIPLY")
    mix.inputs["Factor"].default_value = 1.0
    link(m, d.outputs["Color"], mix.inputs["A"])
    mix.inputs["B"].default_value = (*tint, 1)
    link(m, mix.outputs["Result"], b.inputs["Base Color"])
    r = img("rough.jpg", True)
    mul = node(m, "ShaderNodeMath", operation="MULTIPLY")
    mul.inputs[1].default_value = rough_mul
    link(m, r.outputs["Color"], mul.inputs[0])
    link(m, mul.outputs["Value"], b.inputs["Roughness"])
    if normal > 0 and os.path.exists(os.path.join(A, "textures", folder, "nor.jpg")):
        n = img("nor.jpg", True)
        nm = node(m, "ShaderNodeNormalMap")
        nm.inputs["Strength"].default_value = normal
        link(m, n.outputs["Color"], nm.inputs["Color"])
        link(m, nm.outputs["Normal"], b.inputs["Normal"])
    return m

def add_aov(m, name, value=None, color=None):
    out = node(m, "ShaderNodeOutputAOV", aov_name=name)
    if value is not None:
        out.inputs["Value"].default_value = value
    if color is not None:
        link(m, color, out.inputs["Color"])
    return out

def with_click(m, cid):
    c = m.copy()
    c.name = f"{m.name}_click{cid}"
    add_aov(c, "click", value=cid / 255.0)
    return c

def dynamic(name, slot, rough=0.55, disc_radius=None):
    """White surface that reports (u, v, slot) so the app can place album art there."""
    m = principled(name, (1, 1, 1), rough)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Coat Weight"].default_value = 0.0
    tc = node(m, "ShaderNodeTexCoord")
    sep = node(m, "ShaderNodeSeparateXYZ")
    comb = node(m, "ShaderNodeCombineXYZ")
    if disc_radius:
        # Map the disc's local XY (-r..r) to 0..1
        link(m, tc.outputs["Object"], sep.inputs["Vector"])
        for i, axis in enumerate("XY"):
            mm = node(m, "ShaderNodeMath", operation="MULTIPLY_ADD")
            mm.inputs[1].default_value = 0.5 / disc_radius
            mm.inputs[2].default_value = 0.5
            link(m, sep.outputs[axis], mm.inputs[0])
            link(m, mm.outputs["Value"], comb.inputs[i])
    else:
        link(m, tc.outputs["UV"], sep.inputs["Vector"])
        link(m, sep.outputs["X"], comb.inputs["X"])
        link(m, sep.outputs["Y"], comb.inputs["Y"])
    comb.inputs["Z"].default_value = slot / 255.0
    add_aov(m, "dyn", color=comb.outputs["Vector"])
    add_aov(m, "mask", value=1.0)
    return m

# Shared materials
walnut = textured("walnut", "black_walnut_veneer_01", scale=1.6, rough_mul=0.75, rot=0)
walnut_light = textured("walnut_shelf", "walnut_veneer", scale=1.4, rough_mul=0.8)
oak = textured("oak", "oak_veneer_01", scale=2.0, rough_mul=0.8)
plaster = textured("plaster", "painted_plaster_wall", scale=0.6, tint=(0.93, 0.84, 0.74), rough_mul=1.0, normal=0.25)
plaster_white = textured("ceiling", "painted_plaster_wall", scale=0.6, tint=(0.95, 0.93, 0.9), normal=0.1)
floor_mat = textured("floor", "wood_floor", scale=0.5, rough_mul=0.9, normal=0.4)
linen = textured("linen", "rough_linen", scale=6, tint=(0.98, 0.92, 0.82), normal=0.2)
aluminium = principled("aluminium", (0.91, 0.91, 0.92), 0.22, 1.0)
chrome = principled("chrome", (0.95, 0.95, 0.95), 0.08, 1.0)
brass = principled("brass", (0.83, 0.62, 0.33), 0.28, 1.0)
black_satin = principled("black_satin", (0.025, 0.025, 0.025), 0.42)
black_rubber = principled("rubber", (0.02, 0.02, 0.02), 0.8)
paper = principled("paper", (0.82, 0.79, 0.73), 0.75)
ceramic = principled("ceramic", (0.86, 0.84, 0.79), 0.18)
cable = principled("cable", (0.03, 0.03, 0.03), 0.5)

# Vinyl: black, glossy, with radial anisotropy and fine concentric grooves.
vinyl = principled("vinyl", (0.012, 0.012, 0.013), 0.2)
vb = vinyl.node_tree.nodes["Principled BSDF"]
vb.inputs["Anisotropic"].default_value = 0.85
tan = node(vinyl, "ShaderNodeTangent", direction_type="RADIAL", axis="Z")
link(vinyl, tan.outputs["Tangent"], vb.inputs["Tangent"])
tc = node(vinyl, "ShaderNodeTexCoord")
wave = node(vinyl, "ShaderNodeTexWave", wave_type="RINGS", rings_direction="SPHERICAL")
wave.inputs["Scale"].default_value = 260
wave.inputs["Distortion"].default_value = 0.5
link(vinyl, tc.outputs["Object"], wave.inputs["Vector"])
bump = node(vinyl, "ShaderNodeBump")
bump.inputs["Strength"].default_value = 0.06
bump.inputs["Distance"].default_value = 0.0005
link(vinyl, wave.outputs["Color"], bump.inputs["Height"])
link(vinyl, bump.outputs["Normal"], vb.inputs["Normal"])

aluminium_b = aluminium.node_tree.nodes["Principled BSDF"]
aluminium_b.inputs["Anisotropic"].default_value = 0.6
t2 = node(aluminium, "ShaderNodeTangent", direction_type="RADIAL", axis="Z")
link(aluminium, t2.outputs["Tangent"], aluminium_b.inputs["Tangent"])

# ----------------------------------------------------------------------------- geometry helpers

def finish(o, mat, smooth=False, bevel=0.0, segs=3):
    if mat:
        o.data.materials.append(mat)
    if bevel:
        mod = o.modifiers.new("bevel", "BEVEL")
        mod.width = bevel
        mod.segments = segs
        mod.limit_method = "ANGLE"
    if smooth:
        bpy.context.view_layer.objects.active = o
        o.select_set(True)
        bpy.ops.object.shade_smooth_by_angle(angle=math.radians(35))
        o.select_set(False)
    return o

def box(name, size, loc, mat, bevel=0.0, rot=(0, 0, 0), parent=None):
    bpy.ops.mesh.primitive_cube_add(size=1, location=loc, rotation=rot)
    o = bpy.context.active_object
    o.name = name
    o.scale = size
    bpy.ops.object.transform_apply(scale=True)
    if parent:
        o.parent = parent
    return finish(o, mat, smooth=bevel > 0, bevel=bevel)

def cyl(name, r, h, loc, mat, verts=128, rot=(0, 0, 0), cap="NGON", bevel=0.0, parent=None):
    bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=r, depth=h, location=loc, rotation=rot, end_fill_type=cap)
    o = bpy.context.active_object
    o.name = name
    if parent:
        o.parent = parent
    return finish(o, mat, smooth=True, bevel=bevel, segs=2)

def plane(name, w, h, loc, mat, rot=(0, 0, 0), parent=None):
    bpy.ops.mesh.primitive_plane_add(size=1, location=loc, rotation=rot)
    o = bpy.context.active_object
    o.name = name
    o.scale = (w, h, 1)
    bpy.ops.object.transform_apply(scale=True)
    if parent:
        o.parent = parent
    return finish(o, mat)

def empty(name, loc, rot=(0, 0, 0), parent=None):
    e = bpy.data.objects.new(name, None)
    e.location = loc
    e.rotation_euler = rot
    scene.collection.objects.link(e)
    if parent:
        e.parent = parent
    return e

def import_model(asset, loc, rot_z=0.0, keep=None, scale=1.0):
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=os.path.join(A, "models", asset, f"{asset}_2k.gltf"))
    new = [o for o in bpy.data.objects if o not in before]
    root = empty(f"{asset}_root", loc, (0, 0, rot_z))
    root.scale = (scale, scale, scale)
    for o in new:
        if keep and o.type == "MESH" and not any(k in o.name for k in keep):
            bpy.data.objects.remove(o, do_unlink=True)
            continue
        if o.parent is None:
            o.parent = root
    return root

# ----------------------------------------------------------------------------- room

WALL_Y = 0.29
plane("back_wall", 6.0, 3.0, (0, WALL_Y, 1.5), plaster, rot=(math.radians(90), 0, 0))
plane("floor", 6.0, 6.0, (0, -1.6, 0), floor_mat)
plane("ceiling", 6.0, 6.0, (0, -1.6, 2.7), plaster_white, rot=(math.radians(180), 0, 0))
plane("right_wall", 6.0, 3.0, (2.4, -1.6, 1.5), plaster, rot=(math.radians(90), 0, math.radians(90)))
plane("front_wall", 6.0, 3.0, (0, -4.2, 1.5), plaster, rot=(math.radians(90), 0, math.radians(180)))
box("skirting", (6.0, 0.018, 0.09), (0, WALL_Y - 0.009, 0.045), principled("skirting", (0.80, 0.74, 0.66), 0.45), bevel=0.003)

# Left wall with a window opening (y -1.5..-0.3, z 0.85..2.25) for real window light.
LW = -2.4
wl = principled("left_wall", (0.85, 0.78, 0.7), 0.9)
for (y0, y1, z0, z1) in [(-4.2, -1.5, 0, 2.7), (-0.3, WALL_Y, 0, 2.7), (-1.5, -0.3, 0, 0.85), (-1.5, -0.3, 2.25, 2.7)]:
    box("left_wall", (0.12, y1 - y0, z1 - z0), (LW, (y0 + y1) / 2, (z0 + z1) / 2), wl)
frame_mat = principled("window_frame", (0.9, 0.9, 0.88), 0.4)
box("mullion_v", (0.06, 0.04, 1.4), (LW, -0.9, 1.55), frame_mat)
box("mullion_h", (0.06, 1.2, 0.04), (LW, -0.9, 1.55), frame_mat)
for z in (0.87, 2.23):
    box("sill", (0.1, 1.24, 0.05), (LW, -0.9, z), frame_mat)

# ----------------------------------------------------------------------------- furniture

cab = import_model("modern_wooden_cabinet", (0, 0.0, 0))
TOP = 0.68

# Wall shelf with records
SHELF_Z = 1.25
shelf_mat = with_click(walnut_light, CLICK_SHELF)
box("shelf", (1.36, 0.25, 0.028), (-0.30, WALL_Y - 0.125, SHELF_Z - 0.014), shelf_mat, bevel=0.002)

SLEEVE = 0.314

def sleeve(name, slot, parent, loc, rot, face_mat=None, edge=paper, flat=False):
    """A record sleeve: paper box plus a dynamic front face."""
    root = empty(name, loc, rot, parent)
    if flat:
        box(name + "_body", (SLEEVE, SLEEVE, 0.004), (0, 0, 0.002), edge, parent=root)
        plane(name + "_front", SLEEVE * 0.996, SLEEVE * 0.996, (0, 0, 0.0041), face_mat or dynamic(name + "_dyn", slot), parent=root)
    else:
        box(name + "_body", (SLEEVE, 0.004, SLEEVE), (0, 0, SLEEVE / 2), edge, parent=root)
        plane(name + "_front", SLEEVE * 0.996, SLEEVE * 0.996, (0, -0.0021, SLEEVE / 2),
              face_mat or dynamic(name + "_dyn", slot), rot=(math.radians(90), 0, 0), parent=root)
    return root

# Two face-out favourites leaning on the wall
for i, slot in enumerate(FACE):
    sleeve(f"face{i}", slot, None, (-0.82 + i * 0.335, WALL_Y - 0.055, SHELF_Z), (math.radians(-9), 0, math.radians((i - 0.5) * 2)))

# Spines: dynamic slots first, then static records to fill the shelf.
x = -0.30
spine_parent = empty("spines", (0, 0, 0))
palette = [(0.05, 0.05, 0.05), (0.75, 0.72, 0.66), (0.42, 0.12, 0.09), (0.12, 0.2, 0.3), (0.6, 0.45, 0.2),
           (0.18, 0.25, 0.18), (0.82, 0.8, 0.76), (0.3, 0.3, 0.32)]
static_spine_mats = [with_click(principled(f"spine_static{i}", c, 0.6), CLICK_SHELF) for i, c in enumerate(palette)]
i = 0
while x < 0.34:
    t = 0.0045 + random.random() * 0.0015
    lean = math.radians(random.uniform(-0.6, 0.6))
    h = SLEEVE - random.random() * 0.004
    loc = (x + t / 2, WALL_Y - 0.135, SHELF_Z + h / 2)
    if i < len(SPINES):
        box(f"spine_body{i}", (t, 0.30, h), loc, paper, rot=(0, lean, 0), parent=spine_parent)
        plane(f"spine_face{i}", t * 0.98, h * 0.995, (loc[0], loc[1] - 0.1502, loc[2]), dynamic(f"spine_dyn{i}", SPINES[i], 0.6),
              rot=(math.radians(90), lean, 0), parent=spine_parent)
    else:
        box(f"spine_static{i}", (t, 0.30, h), loc, static_spine_mats[random.randrange(len(palette))], rot=(0, lean, 0), parent=spine_parent)
    x += t + random.random() * 0.0008
    i += 1
bookend = principled("bookend", (0.03, 0.03, 0.03), 0.35, 0.8)
box("bookend", (0.004, 0.14, 0.16), (x + 0.004, WALL_Y - 0.135, SHELF_Z + 0.08), bookend)

# Framed picture (Poly Haven, CC0 artwork) with a clear glass instead of the untextured one
frame_root = import_model("hanging_picture_frame_02", (0.74, WALL_Y - 0.002, 1.47), rot_z=0.0, scale=0.92)
glass = bpy.data.materials.new("frame_glass")
glass.use_nodes = True
gn = glass.node_tree
gn.nodes.remove(gn.nodes["Principled BSDF"])
gmix = gn.nodes.new("ShaderNodeMixShader")
gmix.inputs["Fac"].default_value = 0.06
gn.links.new(gn.nodes.new("ShaderNodeBsdfTransparent").outputs[0], gmix.inputs[1])
gl = gn.nodes.new("ShaderNodeBsdfGlossy")
gl.inputs["Roughness"].default_value = 0.03
gn.links.new(gl.outputs[0], gmix.inputs[2])
gn.links.new(gmix.outputs[0], gn.nodes["Material Output"].inputs["Surface"])
for o in frame_root.children_recursive:
    if o.type == "MESH":
        for slot in o.material_slots:
            if slot.material and "glass" in slot.material.name:
                slot.material = glass

# ----------------------------------------------------------------------------- turntable

TT = empty("turntable", (0.04, -0.02, TOP), (0, 0, math.radians(-2)))
tt_walnut = with_click(walnut, CLICK_TURNTABLE)
tt_black = with_click(black_satin, CLICK_TURNTABLE)
tt_alu = with_click(aluminium, CLICK_TURNTABLE)
tt_vinyl = with_click(vinyl, CLICK_TURNTABLE)
box("plinth", (0.46, 0.36, 0.062), (0, 0, 0.012 + 0.031), tt_walnut, bevel=0.006, parent=TT)
box("deck", (0.452, 0.352, 0.004), (0, 0, 0.012 + 0.062 + 0.002), tt_black, bevel=0.002, parent=TT)
for fx in (-0.19, 0.19):
    for fy in (-0.14, 0.14):
        cyl("foot", 0.022, 0.014, (fx, fy, 0.007), black_rubber, verts=48, parent=TT)
DECK = 0.012 + 0.066
PC = (-0.045, 0.0)
cyl("platter", 0.152, 0.02, (PC[0], PC[1], DECK + 0.01), tt_alu, bevel=0.0015, parent=TT)
REC_Z = DECK + 0.02 + 0.0012
cyl("record", 0.1505, 0.0024, (PC[0], PC[1], REC_Z), tt_vinyl, verts=192, parent=TT)
LABEL_R = 0.05
cyl("label", LABEL_R, 0.0006, (PC[0], PC[1], REC_Z + 0.0013), dynamic("label_dyn", LABEL, 0.65, disc_radius=LABEL_R), verts=128, parent=TT)
cyl("spindle", 0.0036, 0.016, (PC[0], PC[1], REC_Z + 0.006), chrome, verts=32, parent=TT)

# Tonearm (resting on the record)
PIV = (0.17, 0.115)
cyl("arm_base", 0.026, 0.026, (PIV[0], PIV[1], DECK + 0.013), tt_alu, bevel=0.002, parent=TT)
cyl("arm_base_ring", 0.03, 0.004, (PIV[0], PIV[1], DECK + 0.002), tt_black, parent=TT)
arm = empty("arm", (PIV[0], PIV[1], DECK + 0.038), (0, 0, math.radians(148)), TT)  # local +Y points along the arm
cyl("arm_pivot", 0.011, 0.02, (0, 0, 0), chrome, verts=48, parent=arm)
cyl("arm_tube", 0.0034, 0.235, (0, 0.105, -0.002), chrome, verts=32, rot=(math.radians(90 - 1.5), 0, 0), parent=arm)
cyl("counterweight", 0.016, 0.03, (0, -0.045, 0), tt_black, verts=64, rot=(math.radians(90), 0, 0), parent=arm)
shell = empty("headshell", (0, 0.228, -0.008), (0, 0, math.radians(22)), arm)
box("shell", (0.018, 0.034, 0.005), (0, 0, 0), tt_black, bevel=0.001, parent=shell)
box("cartridge", (0.012, 0.018, 0.011), (0, 0.004, -0.008), principled("cart", (0.5, 0.05, 0.04), 0.4), bevel=0.001, parent=shell)
box("lift", (0.002, 0.016, 0.002), (0.012, 0.012, 0.002), chrome, parent=shell)
cyl("arm_rest", 0.004, 0.032, (PIV[0] + 0.005, PIV[1] - 0.17, DECK + 0.016), tt_black, verts=24, parent=TT)
cyl("start_button", 0.014, 0.006, (-0.19, -0.145, DECK + 0.003), tt_alu, verts=48, bevel=0.001, parent=TT)
cyl("speed_knob", 0.011, 0.012, (0.19, -0.145, DECK + 0.006), tt_alu, verts=48, bevel=0.001, parent=TT)
led = principled("led", (1, 0.15, 0.05), 0.4)
led.node_tree.nodes["Principled BSDF"].inputs["Emission Color"].default_value = (1, 0.12, 0.04, 1)
led.node_tree.nodes["Principled BSDF"].inputs["Emission Strength"].default_value = 6
cyl("led", 0.0025, 0.002, (-0.155, -0.15, DECK + 0.001), led, verts=16, parent=TT)

# ----------------------------------------------------------------------------- now-playing stand + card

STAND = empty("stand", (-0.74, -0.05, TOP), (0, 0, math.radians(4)))
box("stand_base", (0.36, 0.085, 0.022), (0, 0, 0.011), oak, bevel=0.003, parent=STAND)
box("stand_lip", (0.36, 0.012, 0.03), (0, -0.036, 0.022 + 0.012), oak, bevel=0.002, parent=STAND)
sleeve("now_playing", NP_SLEEVE, STAND, (0, -0.02, 0.022), (math.radians(-10), 0, 0))

CARD_HOLDER = empty("card", (-0.36, -0.2, TOP), (0, 0, math.radians(14)))
box("card_block", (0.11, 0.03, 0.018), (0, 0, 0.009), walnut, bevel=0.002, parent=CARD_HOLDER)
card_root = empty("card_tilt", (0, 0.002, 0.016), (math.radians(-12), 0, 0), CARD_HOLDER)
box("card_back", (0.104, 0.0012, 0.072), (0, 0.0007, 0.036), paper, parent=card_root)
plane("card_face", 0.102, 0.07, (0, -0.0001, 0.036), dynamic("card_dyn", CARD, 0.7), rot=(math.radians(90), 0, 0), parent=card_root)

# Recently played stack
STK = empty("stack", (0.75, -0.03, TOP), (0, 0, math.radians(-7)))
for k, slot in enumerate(reversed(STACK)):
    sleeve(f"stack{k}", slot, STK, (random.uniform(-0.008, 0.008), random.uniform(-0.008, 0.008), k * 0.0042),
           (0, 0, math.radians(random.uniform(-6, 6))), flat=True)

# ----------------------------------------------------------------------------- lamp, decor

LAMP = empty("lamp", (1.0, 0.04, TOP))
lamp_ceramic = with_click(ceramic, CLICK_LAMP)
lamp_brass = with_click(brass, CLICK_LAMP)
bpy.ops.mesh.primitive_uv_sphere_add(segments=96, ring_count=48, radius=0.085, location=(0, 0, 0.1))
base = bpy.context.active_object
base.name = "lamp_base"
base.scale = (1, 1, 1.15)
base.parent = LAMP
finish(base, lamp_ceramic, smooth=True)
cyl("lamp_foot", 0.05, 0.012, (0, 0, 0.006), lamp_brass, parent=LAMP)
cyl("lamp_neck", 0.012, 0.09, (0, 0, 0.23), lamp_brass, parent=LAMP)
shade_fabric = linen.copy()
shade_fabric.name = "shade"
sn = shade_fabric.node_tree
sb = sn.nodes["Principled BSDF"]
sb.inputs["Subsurface Weight"].default_value = 0.0
mixs = sn.nodes.new("ShaderNodeMixShader")
mixs.inputs["Fac"].default_value = 0.3
tr = sn.nodes.new("ShaderNodeBsdfTranslucent")
tr.inputs["Color"].default_value = (0.75, 0.55, 0.36, 1)
out = sn.nodes["Material Output"]
sn.links.new(sb.outputs["BSDF"], mixs.inputs[1])
sn.links.new(tr.outputs["BSDF"], mixs.inputs[2])
sn.links.new(mixs.outputs["Shader"], out.inputs["Surface"])
add_aov(shade_fabric, "click", value=CLICK_LAMP / 255.0)
shade_fabric.use_backface_culling = False
cyl("lamp_shade", 0.15, 0.2, (0, 0, 0.37), shade_fabric, verts=128, cap="NOTHING", parent=LAMP)
bulb = principled("bulb", (1, 0.85, 0.6), 0.2)
cyl("lamp_socket", 0.016, 0.035, (0, 0, 0.29), lamp_brass, parent=LAMP)
bpy.ops.mesh.primitive_uv_sphere_add(radius=0.03, location=(0, 0, 0.33))
bulb_obj = bpy.context.active_object
bulb_obj.parent = LAMP
bulb_obj.data.materials.append(bulb)
bulb_obj.visible_shadow = False

import_model("ceramic_vase_03", (-1.06, 0.12, TOP), scale=0.9)
import_model("brass_candleholders", (-1.12, -0.08, TOP), keep=["brass_candleholder_01"], scale=0.8)
import_model("potted_plant_02", (1.68, -0.05, 0), rot_z=math.radians(200))

# Lamp cable down the back
box("lamp_cable", (0.004, 0.004, TOP), (1.06, WALL_Y - 0.01, TOP / 2), cable)

# Flowers for the vase and the plush companion (all hidden until a job shows one)
exec(open(os.path.join(HERE, "props.py")).read())

# ----------------------------------------------------------------------------- lights

world = bpy.data.worlds.new("world")
scene.world = world
world.use_nodes = True
wn = world.node_tree
env = wn.nodes.new("ShaderNodeTexEnvironment")
env.image = bpy.data.images.load(os.path.join(A, "hdri", "lythwood_room.hdr"))
wn.links.new(env.outputs["Color"], wn.nodes["Background"].inputs["Color"])
bg = wn.nodes["Background"]

bulb_light = bpy.data.lights.new("bulb", "POINT")
bulb_light.shadow_soft_size = 0.025
bl = bpy.data.objects.new("bulb_light", bulb_light)
bl.parent = LAMP
bl.location = (0, 0, 0.335)
scene.collection.objects.link(bl)

# Soft skylight filling the window opening
sky_data = bpy.data.lights.new("sky", "AREA")
sky_data.shape = "RECTANGLE"
sky_data.size = 1.2
sky_data.size_y = 1.4
sky = bpy.data.objects.new("sky", sky_data)
sky.location = (LW + 0.08, -0.9, 1.55)
sky.rotation_euler = (0, math.radians(90), 0)
scene.collection.objects.link(sky)

sun_data = bpy.data.lights.new("sun", "SUN")
sun = bpy.data.objects.new("sun", sun_data)
scene.collection.objects.link(sun)

def aim(obj, direction):
    obj.rotation_euler = Vector(direction).normalized().to_track_quat("-Z", "Y").to_euler()

def emissive(mat, color, strength):
    b = mat.node_tree.nodes["Principled BSDF"]
    b.inputs["Emission Color"].default_value = (*color, 1)
    b.inputs["Emission Strength"].default_value = strength

if MODE == "day":
    bg.inputs["Strength"].default_value = 0.9
    sun_data.energy = 4.5
    sun_data.color = (1.0, 0.96, 0.9)
    sun_data.angle = math.radians(2.5)
    aim(sun, (1.0, 0.75, -0.75))
    bulb_light.energy = 12
    bulb_light.color = (1.0, 0.74, 0.48)
    emissive(bulb, (1, 0.78, 0.5), 8)
    sky_data.energy = 900
    sky_data.color = (0.9, 0.95, 1.0)
elif MODE == "golden":
    bg.inputs["Strength"].default_value = 0.25
    sun_data.energy = 6.0
    sun_data.color = (1.0, 0.58, 0.28)
    sun_data.angle = math.radians(1.5)
    aim(sun, (1.0, 0.85, -0.38))
    bulb_light.energy = 14
    bulb_light.color = (1.0, 0.7, 0.42)
    emissive(bulb, (1, 0.75, 0.45), 10)
    sky_data.energy = 160
    sky_data.color = (1.0, 0.78, 0.6)
else:  # night
    bg.inputs["Strength"].default_value = 0.03
    sun_data.energy = 0.6
    sun_data.color = (0.55, 0.68, 1.0)
    sun_data.angle = math.radians(1.0)
    aim(sun, (1.0, 0.8, -0.55))
    bulb_light.energy = 18
    bulb_light.color = (1.0, 0.66, 0.38)
    emissive(bulb, (1, 0.72, 0.42), 12)
    sky_data.energy = 18
    sky_data.color = (0.5, 0.6, 1.0)

if ROOM != "studio":
    exec(open(os.path.join(HERE, "rooms.py")).read())

# ----------------------------------------------------------------------------- camera

cam_data = bpy.data.cameras.new("cam")
cam_data.lens = 38
cam_data.sensor_fit = "HORIZONTAL"
cam_data.sensor_width = 36
cam = bpy.data.objects.new("cam", cam_data)
scene.collection.objects.link(cam)
cam.location = (0.0, -2.2, 1.84)
aim(cam, Vector((0.0, 0.0, 1.0)) - cam.location)
scene.camera = cam
cam_data.dof.use_dof = True
cam_data.dof.focus_object = TT
cam_data.dof.aperture_fstop = 5.6

# ----------------------------------------------------------------------------- render settings

scene.render.engine = "CYCLES"
cy = scene.cycles
cy.device = "CPU"
cy.samples = SAMPLES
cy.use_adaptive_sampling = True
cy.adaptive_threshold = 0.01
cy.use_denoising = True
cy.denoiser = "OPENIMAGEDENOISE"
cy.max_bounces = 8
cy.diffuse_bounces = 4
cy.glossy_bounces = 4
cy.transmission_bounces = 6
cy.caustics_reflective = False
cy.caustics_refractive = False
cy.sample_clamp_indirect = 8
scene.render.resolution_x = RES
scene.render.resolution_y = int(RES * 10 / 16)
scene.render.resolution_percentage = 100
scene.render.film_transparent = False
scene.view_settings.view_transform = "AgX"
try:
    scene.view_settings.look = LOOK
except TypeError:
    pass
scene.view_settings.exposure = EXPOSURE.get(MODE, 0)

vl = scene.view_layers[0]
vl.use_pass_diffuse_direct = True
vl.use_pass_diffuse_indirect = True
vl.cycles.denoising_store_passes = True
# The lamp's light goes into its own pass so the app can tint it to match the album.
vl.lightgroups.add(name="lamp")
bl.lightgroup = "lamp"
bulb_obj.lightgroup = "lamp"
for name, kind in (("dyn", "COLOR"), ("mask", "VALUE"), ("click", "VALUE")):
    a = vl.aovs.add()
    a.name = name
    a.type = kind

# ----------------------------------------------------------------------------- outputs

JOBS = (arg("--jobs") or ("base" if PASSES else "")).split(",")
JOBS = [j for j in JOBS if j]
DENSITY = float(arg("--density", "2"))     # pixel density of patches and sprites (for zooming in)
SPRITE_DENSITY = float(arg("--sprite-density", str(DENSITY)))   # arm and lid cut-outs
PATCH_SAMPLES = int(arg("--patch-samples", str(SAMPLES)))       # everything but the base
W_FULL, H_FULL = RES, int(RES * 10 / 16)
EV = 2 ** EXPOSURE.get(MODE, 0)
scene.use_nodes = True
tree = scene.node_tree

def reset_outputs():
    for n in list(tree.nodes):
        tree.nodes.remove(n)
    rl = tree.nodes.new("CompositorNodeRLayers")
    comp = tree.nodes.new("CompositorNodeComposite")
    tree.links.new(rl.outputs["Image"], comp.inputs["Image"])
    return rl

def file_out(name, socket, fmt="OPEN_EXR", depth="16", codec="ZIP", mode="RGB"):
    fo = tree.nodes.new("CompositorNodeOutputFile")
    fo.base_path = OUT
    fo.format.file_format = fmt
    fo.format.color_depth = depth
    fo.format.color_mode = mode
    if fmt == "OPEN_EXR":
        fo.format.exr_codec = codec
    fo.file_slots[0].path = name + "_"
    tree.links.new(socket, fo.inputs[0])

def scaled(socket):
    m = tree.nodes.new("CompositorNodeMixRGB")
    m.blend_type = "MULTIPLY"
    m.inputs["Fac"].default_value = 1
    m.inputs[2].default_value = (EV, EV, EV, 1)
    tree.links.new(socket, m.inputs[1])
    return m.outputs["Image"]

def denoised(rl, socket, albedo=True):
    dn = tree.nodes.new("CompositorNodeDenoise")
    dn.prefilter = "ACCURATE"
    tree.links.new(socket, dn.inputs["Image"])
    tree.links.new(rl.outputs["Denoising Normal"], dn.inputs["Normal"])
    if albedo:
        tree.links.new(rl.outputs["Denoising Albedo"], dn.inputs["Albedo"])
    return dn.outputs["Image"]

def plate_outputs(prefix):
    """The full set of layers the app needs for a region: image, diffuse light, lamp light, art tags, click ids."""
    rl = reset_outputs()
    file_out(f"{prefix}plate_{MODE}", scaled(rl.outputs["Image"]))
    add = tree.nodes.new("CompositorNodeMixRGB")
    add.blend_type = "ADD"
    add.inputs["Fac"].default_value = 1
    tree.links.new(rl.outputs["DiffDir"], add.inputs[1])
    tree.links.new(rl.outputs["DiffInd"], add.inputs[2])
    file_out(f"{prefix}light_{MODE}", scaled(denoised(rl, add.outputs["Image"], albedo=False)))
    file_out(f"{prefix}lamp_{MODE}", scaled(denoised(rl, rl.outputs["Combined_lamp"])))
    sa = tree.nodes.new("CompositorNodeSetAlpha")
    sa.mode = "REPLACE_ALPHA"
    tree.links.new(rl.outputs["dyn"], sa.inputs["Image"])
    tree.links.new(rl.outputs["mask"], sa.inputs["Alpha"])
    file_out(f"{prefix}dyn", sa.outputs["Image"], depth="32", mode="RGBA")
    file_out(f"{prefix}click", rl.outputs["click"], depth="32", mode="BW")

def sprite_outputs(prefix):
    """A crop of the full image and the lamp's share of its light."""
    rl = reset_outputs()
    file_out(f"{prefix}_{MODE}", scaled(rl.outputs["Image"]))
    file_out(f"{prefix}_lamp_{MODE}", scaled(denoised(rl, rl.outputs["Combined_lamp"])))

# --- camera geometry, so the app can move objects in perspective (e.g. the tonearm)
from bpy_extras.object_utils import world_to_camera_view

def camera_matrix():
    """3x4 projection from world to full-frame image pixels (origin top-left, y down)."""
    bpy.context.view_layer.update()
    f = cam_data.lens * W_FULL / cam_data.sensor_width
    K = [[f, 0, W_FULL / 2 - cam_data.shift_x * W_FULL], [0, f, H_FULL / 2 + cam_data.shift_y * W_FULL], [0, 0, 1]]
    loc, rot = cam.matrix_world.decompose()[0:2]
    R = rot.to_matrix().transposed()
    T = -(R @ loc)
    flip = [[1, 0, 0], [0, -1, 0], [0, 0, -1]]
    Rc = [[sum(flip[i][k] * R[k][j] for k in range(3)) for j in range(3)] for i in range(3)]
    Tc = [sum(flip[i][k] * T[k] for k in range(3)) for i in range(3)]
    RT = [Rc[i] + [Tc[i]] for i in range(3)]
    return [[sum(K[i][k] * RT[k][j] for k in range(3)) for j in range(4)] for i in range(3)]

def descendants(obj):
    out = [obj]
    for c in obj.children:
        out += descendants(c)
    return out

def screen_bounds(objs, margin):
    """Normalised (x0, y0, x1, y1) with origin bottom-left, as Blender's render border wants."""
    bpy.context.view_layer.update()
    xs, ys = [], []
    for o in objs:
        if o.type != "MESH":
            continue
        for c in o.bound_box:
            v = world_to_camera_view(scene, cam, o.matrix_world @ Vector(c))
            xs.append(v.x); ys.append(v.y)
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    mx, my = (x1 - x0) * margin, (y1 - y0) * margin
    return max(0, x0 - mx), max(0, y0 - my), min(1, x1 + mx), min(1, y1 + my)

def set_border(b, density=None):
    """Pixel-aligned border at the patch density. Returns the rect as (x, y, w, h), top-left origin, normalised."""
    density = density or DENSITY
    We, He = round(W_FULL * density), round(H_FULL * density)
    px0, px1 = math.floor(b[0] * We), math.ceil(b[2] * We)
    py0, py1 = math.floor(b[1] * He), math.ceil(b[3] * He)
    r = scene.render
    r.resolution_percentage = int(round(density * 100))
    r.use_border, r.use_crop_to_border = True, True
    r.border_min_x, r.border_max_x = px0 / We, px1 / We
    r.border_min_y, r.border_max_y = py0 / He, py1 / He
    return [px0 / We, 1 - py1 / He, (px1 - px0) / We, (py1 - py0) / He]

def clear_border():
    r = scene.render
    r.use_border = r.use_crop_to_border = False
    r.resolution_percentage = 100

def render_still(path):
    scene.render.filepath = path
    scene.render.image_settings.file_format = "PNG"
    bpy.ops.render.render(write_still=True)

# Turntable styles. The modern one is built above; more come from turntables.py (with --styles).
STYLES = {"modern": dict(root=TT, arm=arm, piv=PIV, pc=PC, arm_z=DECK + 0.038, arm_len=0.228,
                         rest_pos=(PIV[0] + 0.005, PIV[1] - 0.17), r_lead=0.146, r_end=0.064, arm_default=148, lid=None)}
if "--styles" in ARGS:
    exec(open(os.path.join(HERE, "turntables.py")).read())

# Tonearm angles (degrees about the turntable's vertical axis; local +Y points along the arm).
ARM_LIFT = 2.2

def arm_yaw_for_radius(st, r):
    best = None
    for i in range(0, 1200):
        yaw = 100 + i * 0.1
        a = math.radians(yaw)
        sx, sy = st["piv"][0] - st["arm_len"] * math.sin(a), st["piv"][1] + st["arm_len"] * math.cos(a)
        d = abs(math.hypot(sx - st["pc"][0], sy - st["pc"][1]) - r)
        if best is None or d < best[0]:
            best = (d, yaw)
    return best[1]

def arm_info(st):
    rp, pv = st["rest_pos"], st["piv"]
    return {"pivot": [pv[0], pv[1], st["arm_z"]], "length": st["arm_len"],
            "rest": math.degrees(math.atan2(-(rp[0] - pv[0]), rp[1] - pv[1])) % 360,
            "lead": arm_yaw_for_radius(st, st["r_lead"]), "end": arm_yaw_for_radius(st, st["r_end"]),
            "lift": ARM_LIFT, "center": [st["pc"][0], st["pc"][1]], "rLead": st["r_lead"], "rEnd": st["r_end"]}

for st in STYLES.values():
    st["info"] = arm_info(st)
arm_parts = descendants(arm)

def show_style(name, hide_arm=False, hide_lid=False):
    """Only this turntable renders (name None: none of them)."""
    for n, st in STYLES.items():
        for o in descendants(st["root"]):
            o.hide_render = n != name
    st = STYLES.get(name)
    if st and hide_arm:
        for o in descendants(st["arm"]):
            o.hide_render = True
    if st and hide_lid and st["lid"]:
        for o in descendants(st["lid"]["hinge"]):
            o.hide_render = True

def cutout(prefix, parts, rect):
    """Renders the crop with `parts`, without them, and their coverage alone (see pack_plates.py)."""
    sprite_outputs(f"{prefix}_with")
    render_still(os.path.join(OUT, f"{prefix}_preview_{MODE}.png"))
    hidden = [o for o in parts if not o.hide_render]
    for o in hidden:
        o.hide_render = True
    rl = reset_outputs()
    file_out(f"{prefix}_without_{MODE}", scaled(rl.outputs["Image"]))
    bpy.ops.render.render()
    for o in hidden:
        o.hide_render = False
    others = [o for o in scene.objects if o.type in ("MESH", "CURVE") and o not in parts]
    for o in others:
        o.is_holdout = True
    scene.render.film_transparent = True
    cy.samples, cy.use_denoising = 16, False
    rl = reset_outputs()
    file_out(f"{prefix}_alpha", rl.outputs["Alpha"], mode="BW")
    bpy.ops.render.render()
    cy.samples, cy.use_denoising = PATCH_SAMPLES, True
    for o in others:
        o.is_holdout = False
    scene.render.film_transparent = False

def lid_info(st):
    lid = st["lid"]
    if not lid:
        return None
    return {"hinge": list(lid["hinge_pos"]), "open": lid["open"], "angles": lid["angles"], "planeZ": lid["plane_z"]}

# Where butterflies can land (world points; the app projects them with P).
PERCH_LOCAL = {"modern": [(-0.205, -0.15, 0.074), (0.215, 0.05, 0.078)], "suitcase": [(-0.19, -0.14, 0.097)],
               "vintage": [(-0.215, -0.165, 0.097), (0.2, 0.15, 0.097)]}

def perch_points():
    bpy.context.view_layer.update()
    W = lambda o, p: list(o.matrix_world @ Vector(p))
    out = {"lamp": [W(LAMP, (-0.11, -0.09, 0.47)), W(LAMP, (-0.02, -0.145, 0.47))],
           "stack": [W(STK, (0.03, -0.05, 0.017))],
           "stand": [W(STAND, (0.07, 0.035, 0.33))],
           "shelf": [[0.05, WALL_Y - 0.2, SHELF_Z + 0.314], [-0.2, WALL_Y - 0.2, SHELF_Z + 0.314]]}
    head = bpy.data.objects.get("bear_head")
    if head:
        out["bear"] = [list(head.matrix_world @ Vector((0, 0, 1.0)))]
    for kind, pts in HEADS.items():
        out[f"vase_{kind}"] = pts
    for name, st in STYLES.items():
        out[f"tt_{name}"] = [W(st["root"], p) for p in PERCH_LOCAL.get(name, [])]
    if "GARDEN_ENTRY" in globals():
        out["entry"] = [list(GARDEN_ENTRY)]
    return out

geometry = {
    "perches": perch_points(),
    "width": W_FULL, "height": H_FULL, "P": camera_matrix(),
    "turntable": [list(r) for r in TT.matrix_world],
    "arm": STYLES["modern"]["info"],
    "styles": {n: {"turntable": [list(r) for r in st["root"].matrix_world], "arm": st["info"], "lid": lid_info(st)}
               for n, st in STYLES.items()},
    "layers": {}, "sprites": {},
    "albedo": {str(k): v for k, v in ALBEDO.items()},
}

for job in JOBS:
    cy.samples = SAMPLES if job == "base" else PATCH_SAMPLES
    if job == "base":
        # The room without the turntable: the app draws the chosen turntable (tt_ job) and its arm (arm_ job).
        clear_border()
        show_style(None)
        plate_outputs("")
        render_still(os.path.join(OUT, f"preview_{MODE}.png"))
        show_style("modern")
    elif job.startswith("tt_"):
        # The turntable without its arm or lid (the app draws those), at patch density for zooming in.
        name = job[3:]
        st = STYLES.get(name)
        if not st:
            print("JOB SKIPPED (unknown turntable)", job)
            continue
        rect = set_border(screen_bounds(descendants(st["root"]), 0.25))
        show_style(name, hide_arm=True, hide_lid=True)
        plate_outputs(f"{job}_")
        render_still(os.path.join(OUT, f"{job}_preview_{MODE}.png"))
        show_style("modern")
        geometry["layers"][job] = {"rect": rect, "density": DENSITY}
    elif job.startswith("arm_"):
        # The arm on its own, at the rest, lead-in and run-out angles, with its exact shadow.
        name = job[4:]
        st = STYLES.get(name)
        if not st:
            print("JOB SKIPPED (unknown turntable)", job)
            continue
        show_style(name, hide_lid=True)
        parts = descendants(st["arm"])
        info = st["info"]
        for tag, yaw in (("rest", info["rest"]), ("lead", info["lead"]), ("end", info["end"])):
            st["arm"].rotation_euler = (0, 0, math.radians(yaw))
            rect = set_border(screen_bounds(parts, 0.35), density=SPRITE_DENSITY)
            cutout(f"{job}_{tag}", parts, rect)
            geometry["sprites"][f"{job}_{tag}"] = {"rect": rect, "yaw": yaw, "density": SPRITE_DENSITY}
        st["arm"].rotation_euler = (0, 0, math.radians(st["arm_default"]))
        show_style("modern")
    elif job.startswith("lid_"):
        # A hinged lid at a few angles; the app turns the nearest ones about the hinge.
        name = job[4:]
        st = STYLES.get(name)
        if not st or not st["lid"]:
            print("JOB SKIPPED (no lid)", job)
            continue
        show_style(name)
        st["arm"].rotation_euler = (0, 0, math.radians(st["info"]["rest"]))
        hinge = st["lid"]["hinge"]
        parts = descendants(hinge)
        for k, ang in enumerate(st["lid"]["angles"]):
            hinge.rotation_euler = (-math.radians(ang), 0, 0)
            rect = set_border(screen_bounds(parts, 0.3), density=SPRITE_DENSITY)
            cutout(f"{job}_{k}", parts, rect)
            geometry["sprites"][f"{job}_{k}"] = {"rect": rect, "yaw": ang, "density": SPRITE_DENSITY}
        hinge.rotation_euler = (0, 0, 0)
        st["arm"].rotation_euler = (0, 0, math.radians(st["arm_default"]))
        show_style("modern")
    elif job.startswith("vase_") or job.startswith("bear_"):
        # A variant shown in place: flowers in the vase, or the bear in one outfit. Rendered at the room's own
        # density (nobody zooms in on these) with a margin for shadows and bounce light.
        kind = job.split("_", 1)[1]
        shown = (BOUQUETS.get(kind, []) if job.startswith("vase_") else BEAR_PARTS + OUTFITS.get(kind, []))
        if not shown:
            print("JOB SKIPPED (unknown variant)", job)
            continue
        for o in shown + list(o.parent for o in shown if o.parent):
            o.hide_render = False
        show_style(None)
        bounds_objs = [o for o in shown if o.type == "MESH"]
        rect = set_border(screen_bounds(bounds_objs, 0.12 if job.startswith("vase_") else 0.3), density=1.0)
        plate_outputs(f"{job}_")
        render_still(os.path.join(OUT, f"{job}_preview_{MODE}.png"))
        for o in shown:
            o.hide_render = True
        show_style("modern")
        geometry["layers"][job] = {"rect": rect, "density": 1.0}
    print("JOB DONE", job, MODE)

if JOBS:
    import json
    clear_border()
    # Keep the layers and sprites of earlier runs (jobs can be rendered separately).
    gpath = os.path.join(OUT, f"geometry_{MODE}.json")
    if os.path.exists(gpath):
        old = json.load(open(gpath))
        geometry["layers"] = {**old.get("layers", {}), **geometry["layers"]}
        geometry["sprites"] = {**old.get("sprites", {}), **geometry["sprites"]}
        geometry["styles"] = {**old.get("styles", {}), **geometry["styles"]}
        geometry["perches"] = {**old.get("perches", {}), **geometry["perches"]}
    json.dump(geometry, open(gpath, "w"), indent=1)

if SAVE_BLEND:
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, f"room_{MODE}.blend"))

if LUT:
    # 3D LUT: 64^3 log-encoded linear values -> display colours through the same view transform.
    N, lo, hi = 64, -12.0, 4.0
    img = bpy.data.images.new("lut", 512, 512, float_buffer=True)
    px = [0.0] * (512 * 512 * 4)
    for b in range(N):
        tx, ty = b % 8, b // 8
        for g in range(N):
            for r in range(N):
                X, Y = tx * N + r, ty * N + g
                i = (Y * 512 + X) * 4
                enc = lambda k: 0.0 if k == 0 else 2 ** (lo + (hi - lo) * k / (N - 1))
                px[i:i + 4] = [enc(r), enc(g), enc(b), 1.0]
    img.pixels = px
    scene.view_settings.exposure = 0
    img.save_render(os.path.join(OUT, "lut.png"), scene=scene)
    print("LUT written")
elif not JOBS:
    # --preview-style suitcase --preview-props vase_tulip,bear_beanie: look at a combination in one still.
    if arg("--preview-style"):
        show_style(arg("--preview-style"))
        lid = STYLES[arg("--preview-style")]["lid"]
        if lid:
            lid["hinge"].rotation_euler = (-math.radians(lid["open"]), 0, 0)
    for prop in (arg("--preview-props") or "").split(","):
        if not prop:
            continue
        kind = prop.split("_", 1)[1]
        shown = BOUQUETS.get(kind, []) if prop.startswith("vase_") else BEAR_PARTS + OUTFITS.get(kind, [])
        for o in shown + list(o.parent for o in shown if o.parent):
            o.hide_render = False
    render_still(os.path.join(OUT, f"preview_{MODE}.png"))
    print("RENDERED", MODE, RES)
