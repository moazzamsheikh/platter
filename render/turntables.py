# Two more turntables, built in the same spot as the modern one (hidden unless a job shows them).
# Executed inside build_scene.py after the modern turntable. Each style registers itself in STYLES.

TT_LOC, TT_ROT = (0.04, -0.02, TOP), (0, 0, math.radians(-2))


def leatherette(name, color):
    m = principled(name, color, 0.55)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Coat Weight"].default_value = 0.25
    b.inputs["Coat Roughness"].default_value = 0.35
    geo = node(m, "ShaderNodeNewGeometry")
    vor = node(m, "ShaderNodeTexVoronoi")
    vor.inputs["Scale"].default_value = 900
    link(m, geo.outputs["Position"], vor.inputs["Vector"])
    noi = node(m, "ShaderNodeTexNoise")
    noi.inputs["Scale"].default_value = 140
    link(m, geo.outputs["Position"], noi.inputs["Vector"])
    add = node(m, "ShaderNodeMath", operation="MULTIPLY_ADD")
    add.inputs[1].default_value = 0.3
    link(m, noi.outputs["Fac"], add.inputs[0])
    link(m, vor.outputs["Distance"], add.inputs[2])
    bp = node(m, "ShaderNodeBump")
    bp.inputs["Strength"].default_value = 0.45
    bp.inputs["Distance"].default_value = 0.0004
    link(m, add.outputs["Value"], bp.inputs["Height"])
    link(m, bp.outputs["Normal"], b.inputs["Normal"])
    return m


def cloth(name, color):
    m = principled(name, color, 0.9)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Sheen Weight"].default_value = 0.5
    geo = node(m, "ShaderNodeNewGeometry")
    for direction in ("X", "Z"):
        w = node(m, "ShaderNodeTexWave", wave_type="BANDS", bands_direction=direction)
        w.inputs["Scale"].default_value = 700
        link(m, geo.outputs["Position"], w.inputs["Vector"])
        bp = node(m, "ShaderNodeBump")
        bp.inputs["Strength"].default_value = 0.3
        bp.inputs["Distance"].default_value = 0.0003
        link(m, w.outputs["Fac"], bp.inputs["Height"])
        if direction == "Z":
            link(m, prev.outputs["Normal"], bp.inputs["Normal"])
        prev = bp
    link(m, prev.outputs["Normal"], b.inputs["Normal"])
    return m


def tube(name, pts, radius, mat, parent, cyclic=False):
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "3D"
    cu.bevel_depth = radius
    cu.bevel_resolution = 4
    sp = cu.splines.new("POLY")
    sp.points.add(len(pts) - 1)
    for p, c in zip(sp.points, pts):
        p.co = (*c, 1)
    sp.use_cyclic_u = cyclic
    o = bpy.data.objects.new(name, cu)
    scene.collection.objects.link(o)
    cu.materials.append(mat)
    o.parent = parent
    return o


def rounded_rect(w, d, r, z, n=6):
    """Points around a rounded rectangle (centred), for piping."""
    pts = []
    for cx, cy, a0 in ((w / 2 - r, d / 2 - r, 0), (-w / 2 + r, d / 2 - r, 90), (-w / 2 + r, -d / 2 + r, 180), (w / 2 - r, -d / 2 + r, 270)):
        for k in range(n + 1):
            a = math.radians(a0 + 90 * k / n)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a), z))
    return pts


def platter_parts(root, pc, deck, prefix, mat_platter, mat_mat=None, strobe=False):
    """Platter, record, label and spindle; returns the record's top height."""
    cyl(f"{prefix}_platter", 0.147, 0.016, (pc[0], pc[1], deck + 0.008), mat_platter, bevel=0.0015, parent=root)
    top = deck + 0.016
    if mat_mat:
        cyl(f"{prefix}_mat", 0.145, 0.002, (pc[0], pc[1], top + 0.001), mat_mat, parent=root)
        top += 0.002
    rec_z = top + 0.0012
    cyl(f"{prefix}_record", 0.1505, 0.0024, (pc[0], pc[1], rec_z), tt_vinyl, verts=192, parent=root)
    cyl(f"{prefix}_label", LABEL_R, 0.0006, (pc[0], pc[1], rec_z + 0.0013),
        dynamic(f"{prefix}_label_dyn", LABEL, 0.65, disc_radius=LABEL_R), verts=128, parent=root)
    cyl(f"{prefix}_spindle", 0.0036, 0.016, (pc[0], pc[1], rec_z + 0.006), chrome, verts=32, parent=root)
    return rec_z + 0.0012


# ----------------------------------------------------------------------------- suitcase

def build_suitcase():
    root = empty("tt_suitcase", TT_LOC, TT_ROT)
    W, D, H = 0.42, 0.33, 0.095          # base
    LH = 0.05                            # lid depth
    shell = with_click(leatherette("suitcase_leather", (0.16, 0.018, 0.02)), CLICK_TURNTABLE)
    piping = with_click(principled("piping", (0.78, 0.72, 0.6), 0.5), CLICK_TURNTABLE)
    lining = with_click(cloth("suitcase_lining", (0.62, 0.55, 0.45)), CLICK_TURNTABLE)
    deck_mat = with_click(principled("suitcase_deck", (0.70, 0.66, 0.58), 0.45), CLICK_TURNTABLE)
    grille = with_click(cloth("suitcase_grille", (0.07, 0.06, 0.055)), CLICK_TURNTABLE)
    cream = with_click(principled("cream_plastic", (0.78, 0.74, 0.64), 0.3), CLICK_TURNTABLE)
    chrome_c = with_click(chrome, CLICK_TURNTABLE)
    rubber_c = with_click(principled("platter_rubber", (0.02, 0.02, 0.02), 0.85), CLICK_TURNTABLE)

    # Base: an open box (walls + floor), leather outside, deck panel inside.
    box("sc_base", (W, D, H), (0, 0, H / 2), shell, bevel=0.012, parent=root)
    deck = H + 0.002
    box("sc_deck", (W - 0.024, D - 0.024, 0.004), (0, 0, deck), deck_mat, bevel=0.002, parent=root)
    for z in (H - 0.002,):
        tube("sc_piping", rounded_rect(W + 0.002, D + 0.002, 0.012, z), 0.0025, piping, root, cyclic=True)
    tube("sc_piping_low", rounded_rect(W + 0.002, D + 0.002, 0.012, 0.004), 0.0022, piping, root, cyclic=True)
    # Speaker grille on the front.
    box("sc_grille", (0.24, 0.004, 0.05), (0.04, -D / 2 - 0.001, H * 0.48), grille, bevel=0.003, parent=root)
    box("sc_grille_frame", (0.25, 0.003, 0.058), (0.04, -D / 2 + 0.0005, H * 0.48), cream, bevel=0.004, parent=root)
    # Latches and corner caps
    for x in (-0.15, 0.15):
        box(f"sc_latch{x}", (0.03, 0.008, 0.022), (x, -D / 2 - 0.003, H - 0.006), chrome_c, bevel=0.002, parent=root)
    for x in (-W / 2, W / 2):
        for y in (-D / 2, D / 2):
            bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=12, radius=0.013, location=(x * 0.985, y * 0.985, 0.01))
            c = bpy.context.active_object
            c.name = "sc_corner"
            c.scale = (1, 1, 0.8)
            c.data.materials.append(chrome_c)
            c.parent = root
    for fx in (-0.17, 0.17):
        for fy in (-0.12, 0.12):
            cyl("sc_foot", 0.012, 0.006, (fx, fy, -0.003), black_rubber, verts=32, parent=root)
    # Turntable inside
    pc = (-0.055, 0.0)
    rec_top = platter_parts(root, pc, deck + 0.002, "sc", chrome_c, rubber_c)
    cyl("sc_knob1", 0.012, 0.01, (0.16, -0.12, deck + 0.007), cream, verts=48, bevel=0.002, parent=root)
    cyl("sc_knob2", 0.012, 0.01, (0.16, -0.085, deck + 0.007), cream, verts=48, bevel=0.002, parent=root)
    box("sc_speed", (0.03, 0.012, 0.004), (0.165, -0.045, deck + 0.004), chrome_c, bevel=0.001, parent=root)

    # Tonearm: chrome tube, cream headshell, pivot at back right.
    piv = (0.16, 0.10)
    arm_z = deck + 0.03
    cyl("sc_arm_base", 0.02, 0.022, (piv[0], piv[1], deck + 0.011), cream, bevel=0.002, parent=root)
    a = empty("sc_arm", (piv[0], piv[1], arm_z), (0, 0, math.radians(150)), root)
    L = 0.205
    cyl("sc_arm_pivot", 0.009, 0.016, (0, 0, 0), chrome_c, verts=48, parent=a)
    cyl("sc_arm_tube", 0.003, L - 0.01, (0, (L - 0.01) / 2 - 0.005, -0.003), chrome_c, verts=32, rot=(math.radians(90 - 3), 0, 0), parent=a)
    cyl("sc_arm_weight", 0.011, 0.02, (0, -0.032, 0), cream, verts=48, rot=(math.radians(90), 0, 0), parent=a)
    hs = empty("sc_headshell", (0, L, -0.011), (0, 0, math.radians(20)), a)
    box("sc_shell", (0.016, 0.03, 0.006), (0, 0, 0), cream, bevel=0.002, parent=hs)
    box("sc_cart", (0.011, 0.016, 0.009), (0, 0.003, -0.007), principled("sc_cartm", (0.05, 0.05, 0.05), 0.4), bevel=0.001, parent=hs)
    rest = (piv[0] + 0.004, piv[1] - 0.15)
    cyl("sc_arm_rest", 0.0035, 0.026, (rest[0], rest[1], deck + 0.013), cream, verts=24, parent=root)

    # Lid: hinged along the back top edge; its own frame has the hinge at the origin and spans y in [-D, 0].
    hinge = empty("sc_lid_hinge", (0, D / 2, H), (0, 0, 0), root)
    lid_parts = []
    lid = box("sc_lid", (W, D, LH), (0, -D / 2, LH / 2), shell, bevel=0.012, parent=hinge)
    lid_parts.append(lid)
    lid_parts.append(box("sc_lid_lining", (W - 0.02, D - 0.02, 0.003), (0, -D / 2, 0.001), lining, bevel=0.002, parent=hinge))
    lid_parts.append(tube("sc_lid_piping", rounded_rect(W + 0.002, D + 0.002, 0.012, LH - 0.002), 0.0025, piping, hinge, cyclic=True))
    pts = rounded_rect(W + 0.002, D + 0.002, 0.012, 0.003)
    lid_parts.append(tube("sc_lid_piping2", [(x, y - D / 2, z) for x, y, z in pts], 0.0022, piping, hinge, cyclic=True))
    lid_parts[-2].location = (0, -D / 2, 0)
    # Leather handle on the front of the lid.
    hp = [(-0.05, -D - 0.002, LH * 0.5)]
    for k in range(9):
        t = k / 8
        hp.append((-0.05 + 0.1 * t, -D - 0.014 - 0.012 * math.sin(math.pi * t), LH * 0.5 - 0.004 * math.sin(math.pi * t)))
    hp.append((0.05, -D - 0.002, LH * 0.5))
    lid_parts.append(tube("sc_handle", hp, 0.005, with_click(leatherette("handle_leather", (0.1, 0.05, 0.025)), CLICK_TURNTABLE), hinge))
    for x in (-0.15, 0.15):
        lid_parts.append(box(f"sc_lid_latch{x}", (0.03, 0.008, 0.016), (x, -D - 0.003, 0.009), chrome_c, bevel=0.002, parent=hinge))
    for x in (-W / 2, W / 2):
        for y in (-D, 0):
            bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=12, radius=0.013, location=(x * 0.985, y * 0.985 + (0.002 if y < 0 else -0.002), LH - 0.008))
            c = bpy.context.active_object
            c.name = "sc_lid_corner"
            c.scale = (1, 1, 0.8)
            c.data.materials.append(chrome_c)
            c.parent = hinge
            lid_parts.append(c)
    # The lid opens by turning about the hinge's x axis; negative angles lift the front.
    STYLES["suitcase"] = dict(root=root, arm=a, piv=piv, pc=pc, arm_z=arm_z, arm_len=L, rest_pos=rest, r_lead=0.146,
                              r_end=0.064, arm_default=150,
                              lid=dict(hinge=hinge, hinge_pos=(0, D / 2, H), parts=lid_parts, open=102.0,
                                       angles=[0.0, 38.0, 72.0, 102.0], plane_z=LH / 2))


# ----------------------------------------------------------------------------- vintage

def strobe_platter(name):
    m = principled(name, (0.9, 0.9, 0.9), 0.18, 1.0)
    b = m.node_tree.nodes["Principled BSDF"]
    # Rows of dots around the rim, like a speed strobe.
    tc = node(m, "ShaderNodeTexCoord")
    sep = node(m, "ShaderNodeSeparateXYZ")
    link(m, tc.outputs["Object"], sep.inputs["Vector"])
    ang = node(m, "ShaderNodeMath", operation="ARCTAN2")
    link(m, sep.outputs["Y"], ang.inputs[0])
    link(m, sep.outputs["X"], ang.inputs[1])
    mul = node(m, "ShaderNodeMath", operation="MULTIPLY")
    mul.inputs[1].default_value = 180 / math.pi
    link(m, ang.outputs["Value"], mul.inputs[0])
    sine = node(m, "ShaderNodeMath", operation="SINE")
    link(m, mul.outputs["Value"], sine.inputs[0])
    band = node(m, "ShaderNodeMapRange")
    band.inputs["From Min"].default_value = 0.004
    band.inputs["From Max"].default_value = 0.0
    zabs = node(m, "ShaderNodeMath", operation="ABSOLUTE")
    link(m, sep.outputs["Z"], zabs.inputs[0])
    link(m, zabs.outputs["Value"], band.inputs["Value"])
    dots = node(m, "ShaderNodeMath", operation="GREATER_THAN")
    dots.inputs[1].default_value = 0.4
    link(m, sine.outputs["Value"], dots.inputs[0])
    k = node(m, "ShaderNodeMath", operation="MULTIPLY")
    link(m, dots.outputs["Value"], k.inputs[0])
    link(m, band.outputs["Result"], k.inputs[1])
    mx = node(m, "ShaderNodeMix", data_type="RGBA")
    link(m, k.outputs["Value"], mx.inputs["Factor"])
    mx.inputs["A"].default_value = (0.9, 0.9, 0.9, 1)
    mx.inputs["B"].default_value = (0.15, 0.15, 0.15, 1)
    link(m, mx.outputs["Result"], b.inputs["Base Color"])
    return m


def hammertone(name, color):
    m = principled(name, color, 0.35, 0.6)
    b = m.node_tree.nodes["Principled BSDF"]
    geo = node(m, "ShaderNodeNewGeometry")
    vor = node(m, "ShaderNodeTexVoronoi", feature="SMOOTH_F1")
    vor.inputs["Scale"].default_value = 260
    link(m, geo.outputs["Position"], vor.inputs["Vector"])
    bp = node(m, "ShaderNodeBump")
    bp.inputs["Strength"].default_value = 0.25
    bp.inputs["Distance"].default_value = 0.0006
    link(m, vor.outputs["Distance"], bp.inputs["Height"])
    link(m, bp.outputs["Normal"], b.inputs["Normal"])
    return m


def build_vintage():
    root = empty("tt_vintage", TT_LOC, TT_ROT)
    teak = with_click(textured("teak", "walnut_veneer", scale=1.6, tint=(1.0, 0.72, 0.5), rough_mul=0.6), CLICK_TURNTABLE)
    plate = with_click(hammertone("deck_plate", (0.55, 0.56, 0.55)), CLICK_TURNTABLE)
    chrome_c = with_click(chrome, CLICK_TURNTABLE)
    strobe = with_click(strobe_platter("strobe"), CLICK_TURNTABLE)
    mat = with_click(principled("vintage_mat", (0.03, 0.03, 0.03), 0.9), CLICK_TURNTABLE)
    bakelite = with_click(principled("bakelite", (0.03, 0.02, 0.015), 0.25), CLICK_TURNTABLE)
    W, D = 0.47, 0.37
    box("vt_plinth", (W, D, 0.085), (0, 0, 0.0425 + 0.006), teak, bevel=0.016, parent=root)
    box("vt_plate", (W - 0.05, D - 0.05, 0.006), (0, 0, 0.091 + 0.003), plate, bevel=0.004, parent=root)
    deck = 0.097
    for fx in (-0.2, 0.2):
        for fy in (-0.15, 0.15):
            cyl("vt_foot", 0.018, 0.008, (fx, fy, 0.003), black_rubber, verts=32, parent=root)
    pc = (-0.04, 0.0)
    platter_parts(root, pc, deck, "vt", strobe, mat)
    # Controls: speed lever and an on/off switch with a chrome surround.
    cyl("vt_switch_ring", 0.016, 0.004, (-0.175, -0.13, deck + 0.002), chrome_c, verts=48, parent=root)
    box("vt_switch", (0.006, 0.018, 0.01), (-0.175, -0.13, deck + 0.008), bakelite, bevel=0.002, parent=root)
    box("vt_speed_slot", (0.05, 0.006, 0.001), (0.17, -0.14, deck + 0.0005), bakelite, parent=root)
    cyl("vt_speed_knob", 0.008, 0.016, (0.185, -0.14, deck + 0.008), bakelite, verts=32, bevel=0.002, parent=root)
    # S-shaped arm (flat in its own plane, so it can be turned in perspective exactly).
    piv = (0.17, 0.11)
    arm_z = deck + 0.042
    cyl("vt_arm_base", 0.024, 0.03, (piv[0], piv[1], deck + 0.015), chrome_c, bevel=0.003, parent=root)
    cyl("vt_arm_collar", 0.028, 0.006, (piv[0], piv[1], deck + 0.003), bakelite, parent=root)
    a = empty("vt_arm", (piv[0], piv[1], arm_z), (0, 0, math.radians(150)), root)
    L = 0.232
    cyl("vt_arm_gimbal", 0.012, 0.022, (0, 0, 0), chrome_c, verts=48, parent=a)
    s_pts = []
    for k in range(25):
        t = k / 24
        y = -0.005 + (L - 0.02) * t
        x = 0.022 * math.sin(2 * math.pi * t) * (1 - 0.3 * t)
        s_pts.append((x, y, -0.002 - 0.004 * t))
    tube("vt_arm_tube", s_pts, 0.0036, chrome_c, a)
    cyl("vt_arm_weight", 0.017, 0.028, (0, -0.045, 0), bakelite, verts=64, rot=(math.radians(90), 0, 0), bevel=0.003, parent=a)
    hs = empty("vt_headshell", (0, L, -0.01), (0, 0, math.radians(18)), a)
    box("vt_shell", (0.02, 0.036, 0.005), (0, 0, 0), chrome_c, bevel=0.0015, parent=hs)
    box("vt_cart", (0.013, 0.018, 0.011), (0, 0.004, -0.008), principled("vt_cartm", (0.6, 0.45, 0.1), 0.35), bevel=0.001, parent=hs)
    box("vt_finger", (0.003, 0.018, 0.002), (0.014, 0.02, 0.002), chrome_c, parent=hs)
    rest = (piv[0] + 0.006, piv[1] - 0.17)
    cyl("vt_arm_rest", 0.004, 0.034, (rest[0], rest[1], deck + 0.017), chrome_c, verts=24, parent=root)
    STYLES["vintage"] = dict(root=root, arm=a, piv=piv, pc=pc, arm_z=arm_z, arm_len=L, rest_pos=rest, r_lead=0.146,
                             r_end=0.064, arm_default=150, lid=None)


build_suitcase()
build_vintage()
for name in ("suitcase", "vintage"):
    for o in descendants(STYLES[name]["root"]):
        o.hide_render = True
