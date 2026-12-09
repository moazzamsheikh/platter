"""
Room variants. build_scene.py builds the studio, then runs this file (with --room den|garden) to
re-dress it: the camera, the cabinet top, the turntable, the shelf and every prop stay exactly where
they are, so all the app's geometry (arm, lid, slots, click map) is shared between rooms.

  den     Vintage den: green jacquard wallpaper over a panelled wainscot, a mahogany sideboard with
          turned legs, a gilt-framed landscape, a dark walnut shelf on brass brackets, green glazed lamp.
  garden  Garden studio: sage plaster and a tall steel-framed window onto a garden (an HDRI that the
          camera sees through the glass), with the sun coming in through it.
"""
import numpy as np

def _tree(root):
    out = [root]
    for c in root.children:
        out += _tree(c)
    return out

def remove_tree(root):
    for o in reversed(_tree(root)):
        bpy.data.objects.remove(o, do_unlink=True)

def bounds(objs):
    bpy.context.view_layer.update()
    pts = [o.matrix_world @ Vector(c) for o in objs if o.type == "MESH" for c in o.bound_box]
    return Vector((min(p.x for p in pts), min(p.y for p in pts), min(p.z for p in pts))), \
           Vector((max(p.x for p in pts), max(p.y for p in pts), max(p.z for p in pts)))

def sphere(name, r, loc, mat, scale=(1, 1, 1), parent=None, seg=48):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=seg, ring_count=seg // 2, radius=r, location=loc)
    o = bpy.context.active_object
    o.name = name
    o.scale = scale
    if parent:
        o.parent = parent
    return finish(o, mat, smooth=True)

def set_material(name, mat):
    o = bpy.data.objects[name]
    o.data.materials.clear()
    o.data.materials.append(mat)

def coat(m, weight=0.3, rough=0.12):
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Coat Weight"].default_value = weight
    b.inputs["Coat Roughness"].default_value = rough
    return m

def wall_cut(name, mat, hole):
    """The back wall as one plane with a rectangular opening (x0, x1, z0, z1), so the plaster texture is seamless."""
    old = bpy.data.objects["back_wall"]
    bpy.data.objects.remove(old, do_unlink=True)
    w = plane(name, 6.0, 3.0, (0, WALL_Y, 1.5), mat, rot=(math.radians(90), 0, 0))
    x0, x1, z0, z1 = hole
    bpy.ops.mesh.primitive_cube_add(size=1, location=((x0 + x1) / 2, WALL_Y, (z0 + z1) / 2))
    cutter = bpy.context.active_object
    cutter.scale = (x1 - x0, 0.2, z1 - z0)
    mod = w.modifiers.new("hole", "BOOLEAN")
    mod.operation = "DIFFERENCE"
    mod.object = cutter
    mod.solver = "EXACT"
    bpy.context.view_layer.objects.active = w
    bpy.ops.object.modifier_apply(modifier="hole")
    bpy.data.objects.remove(cutter, do_unlink=True)
    return w

# ============================================================================= vintage den

def den_wallpaper():
    """Tone-on-tone green: the jacquard's weave (luminance only) plus a faint regency stripe."""
    m = principled("wallpaper", (0.05, 0.12, 0.08), 0.6)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Sheen Weight"].default_value = 0.25
    b.inputs["Sheen Tint"].default_value = (0.6, 0.85, 0.7, 1)
    tc = node(m, "ShaderNodeTexCoord")
    mp = node(m, "ShaderNodeMapping")
    mp.inputs["Scale"].default_value = (1.6, 1.6, 1.6)
    link(m, tc.outputs["Object"], mp.inputs["Vector"])
    folder = os.path.join(A, "textures", "quatrefoil_jacquard_fabric")
    img = bpy.data.images.load(os.path.join(folder, "diff.jpg"), check_existing=True)
    px = np.empty(len(img.pixels), dtype=np.float32)
    img.pixels.foreach_get(px)
    lum = (px.reshape(-1, 4)[:, :3] @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32))
    lo, hi = np.percentile(lum, 2), np.percentile(lum, 98)
    t = node(m, "ShaderNodeTexImage")
    t.image = img
    link(m, mp.outputs["Vector"], t.inputs["Vector"])
    bw = node(m, "ShaderNodeRGBToBW")
    link(m, t.outputs["Color"], bw.inputs["Color"])
    mr = node(m, "ShaderNodeMapRange")
    mr.inputs["From Min"].default_value = float(lo)
    mr.inputs["From Max"].default_value = float(hi)
    link(m, bw.outputs["Val"], mr.inputs["Value"])
    weave = node(m, "ShaderNodeMix", data_type="RGBA")
    weave.inputs["A"].default_value = (0.030, 0.075, 0.050, 1)
    weave.inputs["B"].default_value = (0.062, 0.140, 0.095, 1)
    link(m, mr.outputs["Result"], weave.inputs["Factor"])
    # Stripes 9 cm apart (object X is world X on the wall)
    sep = node(m, "ShaderNodeSeparateXYZ")
    link(m, tc.outputs["Object"], sep.inputs["Vector"])
    wave = node(m, "ShaderNodeMath", operation="PINGPONG")
    wave.inputs[1].default_value = 0.045
    link(m, sep.outputs["X"], wave.inputs[0])
    step = node(m, "ShaderNodeMapRange")
    step.inputs["From Min"].default_value = 0.0285
    step.inputs["From Max"].default_value = 0.0315
    link(m, wave.outputs["Value"], step.inputs["Value"])
    stripe = node(m, "ShaderNodeMix", data_type="RGBA", blend_type="MULTIPLY")
    stripe.inputs["B"].default_value = (0.82, 0.86, 0.84, 1)
    fac = node(m, "ShaderNodeMath", operation="MULTIPLY")
    fac.inputs[1].default_value = 1.0
    link(m, step.outputs["Result"], fac.inputs[0])
    link(m, fac.outputs["Value"], stripe.inputs["Factor"])
    link(m, weave.outputs["Result"], stripe.inputs["A"])
    link(m, stripe.outputs["Result"], b.inputs["Base Color"])
    n = node(m, "ShaderNodeTexImage")
    n.image = bpy.data.images.load(os.path.join(folder, "nor.jpg"), check_existing=True)
    n.image.colorspace_settings.name = "Non-Color"
    link(m, mp.outputs["Vector"], n.inputs["Vector"])
    nm = node(m, "ShaderNodeNormalMap")
    nm.inputs["Strength"].default_value = 0.5
    link(m, n.outputs["Color"], nm.inputs["Color"])
    link(m, nm.outputs["Normal"], b.inputs["Normal"])
    return m

def sideboard(x0, x1, y0, y1):
    """A mahogany sideboard on the cabinet's footprint (wider): drawers over raised-panel doors, turned legs."""
    mahog = coat(textured("mahogany", "black_walnut_veneer_01", scale=1.6, tint=(0.5, 0.23, 0.15), rough_mul=0.5), 0.35)
    mahog_grain_v = coat(textured("mahogany_v", "black_walnut_veneer_01", scale=1.6, tint=(0.5, 0.23, 0.15),
                                  rough_mul=0.5, rot=math.radians(90)), 0.35)
    knob = principled("knob_brass", (0.80, 0.58, 0.30), 0.22, 1.0)
    W = 2.36
    D = y1 - y0
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    SB = empty("sideboard", (cx, cy, 0))
    yf = -D / 2                      # front face (local)
    LEG = 0.13
    TOPT = 0.03
    box("sb_top", (W + 0.05, D + 0.035, TOPT), (0, -0.008, TOP - TOPT / 2), mahog, bevel=0.009, parent=SB)
    box("sb_top_mould", (W + 0.02, D + 0.015, 0.016), (0, -0.004, TOP - TOPT - 0.008), mahog, bevel=0.005, parent=SB)
    body_h = TOP - TOPT - 0.016 - LEG - 0.03
    body_z = LEG + 0.03 + body_h / 2
    box("sb_body", (W, D, body_h), (0, 0, body_z), mahog, bevel=0.003, parent=SB)
    box("sb_base", (W + 0.025, D + 0.02, 0.03), (0, -0.002, LEG + 0.015), mahog, bevel=0.006, parent=SB)
    # Turned legs
    for lx in (-W / 2 + 0.07, 0, W / 2 - 0.07):
        for ly in (yf + 0.06, -yf - 0.06):
            cyl("sb_leg_foot", 0.021, 0.022, (lx, ly, 0.011), mahog, verts=48, bevel=0.003, parent=SB)
            sphere("sb_leg_bun", 0.036, (lx, ly, 0.052), mahog, scale=(1, 1, 0.78), parent=SB)
            cyl("sb_leg_neck", 0.02, 0.03, (lx, ly, 0.088), mahog, verts=48, parent=SB)
            cyl("sb_leg_collar", 0.03, 0.014, (lx, ly, LEG - 0.01), mahog, verts=48, bevel=0.003, parent=SB)
    # Drawers (top row) and doors (below)
    n = 4
    gap = 0.012
    inner_w = W - 0.07
    cw = (inner_w - gap * (n - 1)) / n
    dr_h = 0.105
    dr_top = TOP - TOPT - 0.016 - 0.02
    dr_z = dr_top - dr_h / 2
    door_top = dr_top - dr_h - gap
    door_bot = LEG + 0.03 + 0.025
    door_h = door_top - door_bot
    door_z = (door_top + door_bot) / 2
    for i in range(n):
        x = -inner_w / 2 + cw / 2 + i * (cw + gap)
        box(f"sb_drawer{i}", (cw, 0.022, dr_h), (x, yf - 0.009, dr_z), mahog, bevel=0.004, parent=SB)
        # brass bail pull
        for px in (-0.04, 0.04):
            cyl("sb_pull_post", 0.005, 0.02, (x + px, yf - 0.028, dr_z + 0.008), knob, verts=24,
                rot=(math.radians(90), 0, 0), parent=SB)
        box("sb_pull_plate", (0.1, 0.002, 0.026), (x, yf - 0.0205, dr_z + 0.008), knob, bevel=0.0008, parent=SB)
        cyl("sb_pull_bar", 0.0038, 0.088, (x, yf - 0.037, dr_z - 0.004), knob, verts=24,
            rot=(0, math.radians(90), 0), parent=SB)
        # raised-panel door
        box(f"sb_door{i}", (cw, 0.022, door_h), (x, yf - 0.009, door_z), mahog_grain_v, bevel=0.004, parent=SB)
        box(f"sb_panel{i}", (cw - 0.085, 0.014, door_h - 0.085), (x, yf - 0.022, door_z), mahog_grain_v,
            bevel=0.011, parent=SB)
        kx = x + (cw / 2 - 0.03) * (1 if i % 2 == 0 else -1)
        sphere("sb_knob", 0.011, (kx, yf - 0.04, door_z + 0.02), knob, parent=SB)
        cyl("sb_knob_neck", 0.005, 0.02, (kx, yf - 0.026, door_z + 0.02), knob, verts=24,
            rot=(math.radians(90), 0, 0), parent=SB)
        box("sb_escutcheon", (0.012, 0.002, 0.022), (kx, yf - 0.0205, door_z - 0.02), knob, bevel=0.0008, parent=SB)
    return SB, mahog

def build_den():
    global EXPOSURE
    cab_root = bpy.data.objects["modern_wooden_cabinet_root"]
    lo, hi = bounds(_tree(cab_root))
    remove_tree(cab_root)
    _, mahog = sideboard(lo.x, hi.x, lo.y, min(hi.y, WALL_Y - 0.01))

    # Walls: wallpaper above a panelled wainscot with a chair rail
    paper_mat = den_wallpaper()
    bpy.data.objects.remove(bpy.data.objects["back_wall"], do_unlink=True)
    RAIL = 0.95
    plane("back_wall", 6.0, 3.0 - RAIL, (0, WALL_Y, RAIL + (3.0 - RAIL) / 2), paper_mat, rot=(math.radians(90), 0, 0))
    wains = textured("wainscot", "dark_paneled_wood", scale=0.55, tint=(0.95, 0.8, 0.72), rough_mul=0.7, normal=0.6)
    plane("wainscot", 6.0, RAIL, (0, WALL_Y, RAIL / 2), coat(wains, 0.2), rot=(math.radians(90), 0, 0))
    box("chair_rail", (6.0, 0.026, 0.045), (0, WALL_Y - 0.013, RAIL), mahog, bevel=0.008)
    box("chair_rail_cap", (6.0, 0.034, 0.012), (0, WALL_Y - 0.017, RAIL + 0.026), mahog, bevel=0.004)
    set_material("skirting", mahog)
    set_material("right_wall", paper_mat)
    box("picture_rail", (6.0, 0.02, 0.03), (0, WALL_Y - 0.01, 2.3), mahog, bevel=0.005)

    # Dark walnut shelf on brass brackets
    dark = with_click(coat(textured("walnut_dark", "walnut_veneer", scale=1.4, tint=(0.38, 0.25, 0.19), rough_mul=0.7), 0.25),
                      CLICK_SHELF)
    set_material("shelf", dark)
    bracket = with_click(principled("bracket_brass", (0.78, 0.56, 0.28), 0.3, 1.0), CLICK_SHELF)
    for bx in (-0.88, 0.28):
        box("bracket_wall", (0.014, 0.005, 0.15), (bx, WALL_Y - 0.0025, SHELF_Z - 0.028 - 0.075), bracket, bevel=0.001)
        box("bracket_arm", (0.014, 0.19, 0.005), (bx, WALL_Y - 0.095, SHELF_Z - 0.0305), bracket, bevel=0.001)
        L = math.hypot(0.12, 0.12)
        cyl("bracket_brace", 0.0035, L, (bx, WALL_Y - 0.065, SHELF_Z - 0.028 - 0.065), bracket, verts=16,
            rot=(math.radians(45), 0, 0))

    # Gilt frame with an old landscape (Poly Haven, CC0), in place of the modern print
    old = bpy.data.objects["hanging_picture_frame_02_root"]
    lo, hi = bounds(_tree(old))
    remove_tree(old)
    root = import_model("fancy_picture_frame_01", (0, 0, 0))
    flo, fhi = bounds(_tree(root))
    s = 0.7 / (fhi.x - flo.x)
    root.scale = (s, s, s)
    bpy.context.view_layer.update()
    flo, fhi = bounds(_tree(root))
    root.location = (0.74 - (flo.x + fhi.x) / 2, WALL_Y - 0.004 - fhi.y, 1.50 - (flo.z + fhi.z) / 2)

    # Lamp: deep green glaze, warmer silk shade
    glaze = coat(principled("glaze", (0.03, 0.13, 0.08), 0.12), 0.6, 0.04)
    add_aov(glaze, "click", value=CLICK_LAMP / 255.0)
    set_material("lamp_base", glaze)
    for nd in bpy.data.materials["shade"].node_tree.nodes:
        if nd.type == "BSDF_TRANSLUCENT":
            nd.inputs["Color"].default_value = (0.8, 0.52, 0.3, 1)

    # A darker room bounces less light: open the exposure up a little
    EXPOSURE = {k: v + 0.45 for k, v in EXPOSURE.items()}

# ============================================================================= garden studio

def window_box(x0, x1, y, ztop, gap):
    """A terracotta planter outside the window: tulips (none where the casement swings) and two sunflowers."""
    rnd = random.Random(21)
    root = empty("window_box", (0, 0, 0))
    clay = textured("planter_clay", "painted_plaster_wall", scale=0.8, tint=(0.62, 0.3, 0.18), rough_mul=1.0, normal=0.5)
    box("planter", (x1 - x0, 0.2, 0.2), ((x0 + x1) / 2, y, ztop - 0.1), clay, bevel=0.012, parent=root)
    box("planter_soil", (x1 - x0 - 0.03, 0.17, 0.01), ((x0 + x1) / 2, y, ztop - 0.012), principled("soil", (0.045, 0.032, 0.022), 0.95), parent=root)
    colors = [((0.55, 0.02, 0.05), (0.8, 0.05, 0.1), (0.9, 0.3, 0.3)),
              ((0.7, 0.12, 0.25), (0.95, 0.45, 0.55), (0.98, 0.75, 0.78)),
              ((0.75, 0.3, 0.05), (0.95, 0.6, 0.1), (0.98, 0.85, 0.4)),
              ((0.85, 0.8, 0.7), (0.97, 0.95, 0.9), (0.99, 0.98, 0.95))]
    leaves = Sheet()
    lm = leaf_mat("box_leaf", (0.08, 0.17, 0.07))
    xs = [x for x in [x0 + 0.06 + i * 0.055 for i in range(int((x1 - x0 - 0.12) / 0.055) + 1)]
          if not (gap[0] - 0.02 < x < gap[1] + 0.02)]
    for i, x in enumerate(xs):
        start = Vector((x + rnd.uniform(-0.01, 0.01), y + rnd.uniform(-0.05, 0.05), ztop - 0.012))
        h = rnd.uniform(0.2, 0.36)
        end = start + Vector((rnd.uniform(-0.04, 0.04), rnd.uniform(-0.03, 0.03), h))
        bend = Vector((rnd.uniform(-0.03, 0.03), rnd.uniform(-0.02, 0.02), 0))
        stem(f"box_stem{i}", start, end, bend, 0.003, root)
        _, tan = bezier_at(start, end, bend, 1.0)
        M = frame(end, (tan + Vector((0, -0.25, 0.1))).normalized())
        tulip_head(f"box_tulip{i}", M, root, rnd, colors[rnd.randrange(len(colors))])
        for j in range(2):
            pos, t = bezier_at(start, end, bend, 0.06 + 0.06 * j)
            side = 1 if (i + j) % 2 else -1
            out = t.cross(Vector((0, 1, 0))).normalized() * side
            v, f, uv = petal(0.17, 0.042, nu=14, cup=0.6, curl=-0.3, peak=0.3, twist=0.3 * side, rnd=rnd)
            up = (out * 0.6 + t * 0.8).normalized()
            Ml = Matrix.Translation(pos) @ up.to_track_quat("Y", "Z").to_matrix().to_4x4() @ Matrix.Rotation(rnd.uniform(-0.6, 0.6), 4, "Y")
            leaves.add(v, f, uv, Ml)
    for k, x in enumerate((x0 + 0.05, x1 - 0.08)):
        start = Vector((x, y + 0.04, ztop - 0.012))
        end = start + Vector((0.02 * (1 if k else -1), -0.02, 0.5 + 0.08 * k))
        bend = Vector((0.0, -0.03, 0))
        stem(f"box_sun_stem{k}", start, end, bend, 0.006, root)
        M = frame(end, Vector((0.15 * (1 if k else -1), -1.0, 0.25)).normalized())
        sunflower_head(f"box_sun{k}", M, root, rnd)
        for j in range(3):
            pos, t = bezier_at(start, end, bend, 0.3 + 0.2 * j)
            out = t.cross(Vector((0, 1, 0))).normalized() * (1 if j % 2 else -1)
            v, f, uv = petal(0.12, 0.09, nu=10, nv=8, cup=0.25, curl=-0.2, peak=0.3, fold=0.08, ruffle=0.05, rnd=rnd)
            up = (out * 0.75 + t * 0.65).normalized()
            leaves.add(v, f, uv, Matrix.Translation(pos) @ up.to_track_quat("Y", "Z").to_matrix().to_4x4())
    leaves.build("box_leaves", lm, root)

def build_garden():
    global EXPOSURE
    X0, X1, Z0, Z1 = 0.40, 1.52, 0.86, 2.34
    sage = textured("plaster_sage", "painted_plaster_wall", scale=0.6, tint=(0.60, 0.68, 0.56), rough_mul=1.0, normal=0.25)
    wall_cut("back_wall", sage, (X0, X1, Z0, Z1))
    set_material("right_wall", sage)
    DEP = 0.16
    yr = WALL_Y + DEP / 2
    box("reveal_l", (0.06, DEP, Z1 - Z0 + 0.12), (X0 - 0.03, yr, (Z0 + Z1) / 2), sage)
    box("reveal_r", (0.06, DEP, Z1 - Z0 + 0.12), (X1 + 0.03, yr, (Z0 + Z1) / 2), sage)
    box("reveal_t", (X1 - X0, DEP, 0.06), ((X0 + X1) / 2, yr, Z1 + 0.03), sage)
    box("reveal_b", (X1 - X0, DEP, 0.06), ((X0 + X1) / 2, yr, Z0 - 0.03), sage)
    box("window_ledge", (X1 - X0 + 0.08, DEP + 0.05, 0.025), ((X0 + X1) / 2, WALL_Y + DEP / 2 - 0.025, Z0 - 0.0125),
        coat(textured("ledge_oak", "oak_veneer_01", scale=2.0, rough_mul=0.8), 0.2), bevel=0.004)

    # Steel glazing bars, 3 columns x 4 rows. The lower half of the middle column is a casement,
    # hinged on its left and swung open to the garden (that's how the butterflies get in).
    global GARDEN_ENTRY
    steel = principled("steel_frame", (0.018, 0.02, 0.019), 0.38, 0.7)
    yf = WALL_Y + 0.1
    OUT_W, BAR, DEPTH = 0.04, 0.02, 0.035
    CW = (X1 - X0) / 3
    xa, xb = X0 + CW, X0 + 2 * CW          # casement column
    zc = Z0 + (Z1 - Z0) / 2                 # casement top
    rows = [Z0 + (Z1 - Z0) * j / 4 for j in range(5)]
    box("win_frame_l", (OUT_W, DEPTH, Z1 - Z0), (X0 + OUT_W / 2, yf, (Z0 + Z1) / 2), steel, bevel=0.002)
    box("win_frame_r", (OUT_W, DEPTH, Z1 - Z0), (X1 - OUT_W / 2, yf, (Z0 + Z1) / 2), steel, bevel=0.002)
    box("win_frame_t", (X1 - X0, DEPTH, OUT_W), ((X0 + X1) / 2, yf, Z1 - OUT_W / 2), steel, bevel=0.002)
    box("win_frame_bl", (CW, DEPTH, OUT_W), (X0 + CW / 2, yf, Z0 + OUT_W / 2), steel, bevel=0.002)
    box("win_frame_br", (CW, DEPTH, OUT_W), (xb + CW / 2, yf, Z0 + OUT_W / 2), steel, bevel=0.002)
    box("win_frame_bm", (CW, DEPTH, 0.012), ((xa + xb) / 2, yf, Z0 + 0.006), steel, bevel=0.001)
    for x in (xa, xb):
        box("win_bar_v", (BAR, DEPTH * 0.8, Z1 - Z0), (x, yf, (Z0 + Z1) / 2), steel, bevel=0.0015)
    for j in (1, 2, 3):
        if j == 1:      # the casement has its own bar here
            for cx in (X0 + CW / 2, xb + CW / 2):
                box("win_bar_h", (CW, DEPTH * 0.8, BAR), (cx, yf, rows[j]), steel, bevel=0.0015)
        else:
            box("win_bar_h", (X1 - X0, DEPTH * 0.8, BAR), ((X0 + X1) / 2, yf, rows[j]), steel, bevel=0.0015)
    for (gx0, gx1, gz0, gz1) in ((X0, xa, Z0, Z1), (xb, X1, Z0, Z1), (xa, xb, zc, Z1)):
        plane("win_glass", gx1 - gx0, gz1 - gz0, ((gx0 + gx1) / 2, yf + 0.004, (gz0 + gz1) / 2), glass,
              rot=(math.radians(90), 0, 0))
    # The casement: a sash on a hinge at its left edge, opened 48 degrees outwards (+y)
    hinge = empty("casement", (xa + BAR / 2, yf + DEPTH / 2, 0), (0, 0, math.radians(48)))
    sw, sh = CW - BAR - 0.004, zc - Z0 - 0.012
    sz = Z0 + 0.006 + sh / 2
    sx = sw / 2
    box("sash_l", (0.028, 0.03, sh), (0.014, 0.015, sz), steel, bevel=0.0015, parent=hinge)
    box("sash_r", (0.028, 0.03, sh), (sw - 0.014, 0.015, sz), steel, bevel=0.0015, parent=hinge)
    box("sash_t", (sw, 0.03, 0.028), (sx, 0.015, sz + sh / 2 - 0.014), steel, bevel=0.0015, parent=hinge)
    box("sash_b", (sw, 0.03, 0.028), (sx, 0.015, sz - sh / 2 + 0.014), steel, bevel=0.0015, parent=hinge)
    box("sash_bar", (sw, 0.024, BAR), (sx, 0.015, Z0 + 0.006 + sh / 2), steel, bevel=0.0015, parent=hinge)
    plane("sash_glass", sw - 0.03, sh - 0.03, (sx, 0.016, sz), glass, rot=(math.radians(90), 0, 0), parent=hinge)
    box("sash_handle", (0.008, 0.03, 0.06), (sw - 0.03, -0.012, sz), steel, bevel=0.002, parent=hinge)
    box("casement_stay", (0.006, 0.24, 0.006), (xa + 0.1, yf + 0.12, Z0 + 0.012), steel)
    GARDEN_ENTRY = ((xa + xb) / 2, WALL_Y + 0.05, Z0 + (zc - Z0) * 0.55)

    # No picture on this wall: the window is the picture
    remove_tree(bpy.data.objects["hanging_picture_frame_02_root"])

    # Outside: a planter of tulips and sunflowers on the sill, a tall plant on the terrace
    window_box(X0 + 0.02, X1 - 0.02, WALL_Y + DEP + 0.12, Z0 - 0.025, (xa, xb))
    import_model("potted_plant_01", (X1 - 0.05, WALL_Y + DEP + 0.55, 0.0), rot_z=math.radians(40), scale=1.0)
    import_model("potted_plant_04", (X0 + 0.16, WALL_Y + 0.07, Z0), rot_z=math.radians(30), scale=1.0)

    # The garden: the camera sees the HDRI through the glass at its own strength; the room is lit by it
    # at another (Light Path "Is Camera Ray"), so the view can be bright while the light stays believable.
    env.image = bpy.data.images.load(HDRI_8K if os.path.exists(HDRI_8K) and RES >= 2000 else os.path.join(A, "hdri", "borghese_gardens.hdr"))
    tc = wn.nodes.new("ShaderNodeTexCoord")
    mp = wn.nodes.new("ShaderNodeMapping")
    mp.inputs["Rotation"].default_value = (0, 0, math.radians(GARDEN_ROT))
    wn.links.new(tc.outputs["Generated"], mp.inputs["Vector"])
    wn.links.new(mp.outputs["Vector"], env.inputs["Vector"])
    view_tint = wn.nodes.new("ShaderNodeMix")
    view_tint.data_type = "RGBA"
    view_tint.blend_type = "MULTIPLY"
    view_tint.inputs["Factor"].default_value = 1.0
    wn.links.new(env.outputs["Color"], view_tint.inputs["A"])
    bg_view = wn.nodes.new("ShaderNodeBackground")
    wn.links.new(view_tint.outputs["Result"], bg_view.inputs["Color"])
    lp = wn.nodes.new("ShaderNodeLightPath")
    mix = wn.nodes.new("ShaderNodeMixShader")
    wn.links.new(lp.outputs["Is Camera Ray"], mix.inputs["Fac"])
    wn.links.new(bg.outputs["Background"], mix.inputs[1])
    wn.links.new(bg_view.outputs["Background"], mix.inputs[2])
    wn.links.new(mix.outputs["Shader"], wn.nodes["World Output"].inputs["Surface"])

    if MODE == "day":
        bg.inputs["Strength"].default_value = 1.1
        bg_view.inputs["Strength"].default_value = 1.0
        view_tint.inputs["B"].default_value = (1, 1, 1, 1)
        sun_data.energy = 5.0
        sun_data.color = (1.0, 0.96, 0.9)
        aim(sun, (-0.45, -1.0, -0.85))
        sky_data.energy = 500
    elif MODE == "golden":
        bg.inputs["Strength"].default_value = 0.35
        bg_view.inputs["Strength"].default_value = 0.42
        view_tint.inputs["B"].default_value = (1.0, 0.72, 0.46, 1)
        sun_data.energy = 6.5
        sun_data.color = (1.0, 0.56, 0.26)
        aim(sun, (-0.9, -1.0, -0.33))
        sky_data.energy = 110
    else:
        bg.inputs["Strength"].default_value = 0.03
        bg_view.inputs["Strength"].default_value = 0.022
        view_tint.inputs["B"].default_value = (0.32, 0.45, 0.85, 1)
        sun_data.energy = 0.35
        sun_data.color = (0.55, 0.68, 1.0)
        aim(sun, (-0.5, -1.0, -0.6))
        sky_data.energy = 12
    EXPOSURE = {k: v + (0.3 if k == "golden" else 0.2) for k, v in EXPOSURE.items()}

GARDEN_ROT = float(arg("--garden-rot", "224"))
HDRI_8K = os.path.join(A, "hdri", "borghese_gardens_8k.hdr")

if ROOM == "den":
    build_den()
elif ROOM == "garden":
    build_garden()
else:
    raise SystemExit(f"unknown room {ROOM}")
print("ROOM", ROOM)
