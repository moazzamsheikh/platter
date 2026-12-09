# Flowers for the vase and the plush companion, built procedurally.
# Executed inside build_scene.py, so it uses that script's helpers (principled, node, link, empty, scene, ...).
# Everything here starts hidden; the vase_* and bear_* jobs show one variant at a time and render it as a patch.

import bmesh
from mathutils import Matrix

FACE_SLOT, MUZZLE_SLOT = 4, 5
CLICK_VASE, CLICK_BEAR = 4, 5


def mesh_obj(name, verts, faces, uvs=None, mat=None, parent=None, subsurf=1, solid=0.0):
    me = bpy.data.meshes.new(name)
    me.from_pydata([tuple(v) for v in verts], [], faces)
    if uvs:
        uv = me.uv_layers.new(name="UVMap")
        for poly in me.polygons:
            for li in poly.loop_indices:
                uv.data[li].uv = uvs[me.loops[li].vertex_index]
    me.update()
    for p in me.polygons:
        p.use_smooth = True
    o = bpy.data.objects.new(name, me)
    scene.collection.objects.link(o)
    if parent:
        o.parent = parent
    if mat:
        me.materials.append(mat)
    if solid:
        m = o.modifiers.new("solid", "SOLIDIFY")
        m.thickness = solid
        m.offset = 0
    if subsurf:
        m = o.modifiers.new("sub", "SUBSURF")
        m.levels = m.render_levels = subsurf
    return o


class Sheet:
    """Collects many thin parts (petals, leaves) into one mesh."""
    def __init__(self):
        self.v, self.f, self.uv = [], [], []

    def add(self, verts, faces, uvs, matrix):
        base = len(self.v)
        self.v += [matrix @ Vector(p) for p in verts]
        self.f += [tuple(i + base for i in face) for face in faces]
        self.uv += uvs

    def build(self, name, mat, parent=None, solid=0.0006, subsurf=1):
        return mesh_obj(name, self.v, self.f, self.uv, mat, parent, subsurf=subsurf, solid=solid)


def petal(L, W, nu=10, nv=6, cup=0.3, curl=0.0, tip=0.0, peak=0.6, round_tip=0.0, base=0.12, ruffle=0.0,
          twist=0.0, fold=0.0, rnd=None):
    """A petal or leaf lying along +y from the origin, its inner side facing +z.
    cup bends it across its width, curl along its length (positive: towards the inner side),
    tip bends just the end, fold creases it along the midrib."""
    rnd = rnd or random.Random(0)
    p = math.log(0.5) / math.log(peak)
    verts, uvs, faces = [], [], []
    ph = rnd.uniform(0, 6.28)
    for i in range(nu + 1):
        t = i / nu
        w = math.sin(math.pi * t ** p) ** 0.75
        if round_tip:
            w = max(w, round_tip * math.sqrt(max(0.0, 1 - ((t - 0.55) / 0.45) ** 2)) if t > 0.55 else w)
        w = max(w, base * (1 - t))
        w *= W
        for j in range(nv + 1):
            s = j / nv * 2 - 1
            x = s * w / 2
            y = t * L
            z = cup * (s * s) * w * 0.5 + curl * L * t * t + tip * L * max(0.0, t - 0.7) ** 2 * 6
            z += fold * abs(s) * w * 0.5
            z += ruffle * W * math.sin(s * 5 + t * 7 + ph) * abs(s) * t
            a = twist * t
            x, z = x * math.cos(a) - z * math.sin(a), x * math.sin(a) + z * math.cos(a)
            verts.append((x, y, z))
            uvs.append(((s + 1) / 2, t))
    for i in range(nu):
        for j in range(nv):
            a = i * (nv + 1) + j
            faces.append((a, a + 1, a + nv + 2, a + nv + 1))
    return verts, faces, uvs


def place(phi, theta, r0=0.0, roll=0.0, lift=0.0):
    """Petal matrix around a flower axis (+z): azimuth phi, rising theta from flat, starting r0 out."""
    return (Matrix.Rotation(phi, 4, "Z") @ Matrix.Translation((0, r0, lift)) @ Matrix.Rotation(theta, 4, "X")
            @ Matrix.Rotation(roll, 4, "Y"))


def frame(origin, axis, up=Vector((0, -1, 0))):
    """World matrix at origin whose +z points along axis."""
    q = axis.normalized().to_track_quat("Z", "Y")
    return Matrix.Translation(origin) @ q.to_matrix().to_4x4()


# ----------------------------------------------------------------------------- materials

def petal_mat(name, base, tip, edge=None, translucency=0.35, sheen=0.25, rough=0.45, stripe=None, spots=None):
    """Colour graded from base to tip along the petal (UV v), lit through from behind."""
    m = principled(name, base, rough)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Sheen Weight"].default_value = sheen
    b.inputs["Sheen Roughness"].default_value = 0.4
    b.inputs["Subsurface Weight"].default_value = 0.15
    b.inputs["Subsurface Radius"].default_value = (0.003, 0.002, 0.0015)
    uv = node(m, "ShaderNodeUVMap")
    sep = node(m, "ShaderNodeSeparateXYZ")
    link(m, uv.outputs["UV"], sep.inputs["Vector"])
    ramp = node(m, "ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (*base, 1)
    ramp.color_ramp.elements[1].color = (*tip, 1)
    ramp.color_ramp.elements[0].position = 0.05
    link(m, sep.outputs["Y"], ramp.inputs["Fac"])
    col = ramp.outputs["Color"]
    if edge:
        # Darker / lighter rim: |u - 0.5| near 0.5
        e = node(m, "ShaderNodeMath", operation="SUBTRACT")
        e.inputs[1].default_value = 0.5
        link(m, sep.outputs["X"], e.inputs[0])
        a = node(m, "ShaderNodeMath", operation="ABSOLUTE")
        link(m, e.outputs["Value"], a.inputs[0])
        sm = node(m, "ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
        sm.inputs["From Min"].default_value = 0.3
        sm.inputs["From Max"].default_value = 0.5
        link(m, a.outputs["Value"], sm.inputs["Value"])
        mx = node(m, "ShaderNodeMix", data_type="RGBA")
        link(m, sm.outputs["Result"], mx.inputs["Factor"])
        link(m, col, mx.inputs["A"])
        mx.inputs["B"].default_value = (*edge, 1)
        col = mx.outputs["Result"]
    if stripe:
        # A coloured band down the middle of the lower petal (lilies).
        e = node(m, "ShaderNodeMath", operation="SUBTRACT")
        e.inputs[1].default_value = 0.5
        link(m, sep.outputs["X"], e.inputs[0])
        a = node(m, "ShaderNodeMath", operation="ABSOLUTE")
        link(m, e.outputs["Value"], a.inputs[0])
        sm = node(m, "ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
        sm.inputs["From Min"].default_value = 0.28
        sm.inputs["From Max"].default_value = 0.05
        link(m, a.outputs["Value"], sm.inputs["Value"])
        along = node(m, "ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
        along.inputs["From Min"].default_value = 0.85
        along.inputs["From Max"].default_value = 0.35
        link(m, sep.outputs["Y"], along.inputs["Value"])
        k = node(m, "ShaderNodeMath", operation="MULTIPLY")
        link(m, sm.outputs["Result"], k.inputs[0])
        link(m, along.outputs["Result"], k.inputs[1])
        mx = node(m, "ShaderNodeMix", data_type="RGBA")
        link(m, k.outputs["Value"], mx.inputs["Factor"])
        link(m, col, mx.inputs["A"])
        mx.inputs["B"].default_value = (*stripe, 1)
        col = mx.outputs["Result"]
    if spots:
        vor = node(m, "ShaderNodeTexVoronoi", feature="F1")
        vor.inputs["Scale"].default_value = 26
        link(m, uv.outputs["UV"], vor.inputs["Vector"])
        th = node(m, "ShaderNodeMapRange")
        th.inputs["From Min"].default_value = 0.16
        th.inputs["From Max"].default_value = 0.1
        link(m, vor.outputs["Distance"], th.inputs["Value"])
        low = node(m, "ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
        low.inputs["From Min"].default_value = 0.6
        low.inputs["From Max"].default_value = 0.2
        link(m, sep.outputs["Y"], low.inputs["Value"])
        k = node(m, "ShaderNodeMath", operation="MULTIPLY")
        link(m, th.outputs["Result"], k.inputs[0])
        link(m, low.outputs["Result"], k.inputs[1])
        mx = node(m, "ShaderNodeMix", data_type="RGBA")
        link(m, k.outputs["Value"], mx.inputs["Factor"])
        link(m, col, mx.inputs["A"])
        mx.inputs["B"].default_value = (*spots, 1)
        col = mx.outputs["Result"]
    link(m, col, b.inputs["Base Color"])
    # Mix in translucency so petals glow when the light is behind them.
    nt = m.node_tree
    out = nt.nodes["Material Output"]
    tr = node(m, "ShaderNodeBsdfTranslucent")
    link(m, col, tr.inputs["Color"])
    mix = node(m, "ShaderNodeMixShader")
    mix.inputs["Fac"].default_value = translucency
    link(m, b.outputs["BSDF"], mix.inputs[1])
    link(m, tr.outputs["BSDF"], mix.inputs[2])
    link(m, mix.outputs["Shader"], out.inputs["Surface"])
    # Fine veins
    wave = node(m, "ShaderNodeTexWave", wave_type="BANDS", bands_direction="X")
    wave.inputs["Scale"].default_value = 18
    wave.inputs["Distortion"].default_value = 2
    link(m, uv.outputs["UV"], wave.inputs["Vector"])
    bp = node(m, "ShaderNodeBump")
    bp.inputs["Strength"].default_value = 0.08
    bp.inputs["Distance"].default_value = 0.0003
    link(m, wave.outputs["Fac"], bp.inputs["Height"])
    link(m, bp.outputs["Normal"], b.inputs["Normal"])
    return m


def leaf_mat(name, color=(0.06, 0.16, 0.03), rough=0.42):
    return petal_mat(name, color, tuple(c * 1.25 for c in color), translucency=0.25, sheen=0.05, rough=rough)


stem_mat = principled("stem", (0.07, 0.15, 0.04), 0.5)
vase_click = None  # set below once the vase exists


def stem(name, a, b, bend, radius, parent, mat=stem_mat):
    """Bezier stem from a to b, bowing by `bend` (vector)."""
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "3D"
    cu.bevel_depth = radius
    cu.bevel_resolution = 3
    sp = cu.splines.new("BEZIER")
    sp.bezier_points.add(1)
    p0, p1 = sp.bezier_points
    d = b - a
    p0.co = a
    p0.handle_left = a - d * 0.2
    p0.handle_right = a + d * 0.4 + bend
    p1.co = b
    p1.handle_left = b - d * 0.35 + bend * 0.5
    p1.handle_right = b + d * 0.1
    p0.radius, p1.radius = 1.0, 0.8
    o = bpy.data.objects.new(name, cu)
    scene.collection.objects.link(o)
    cu.materials.append(mat)
    if parent:
        o.parent = parent
    return o


def bezier_at(a, b, bend, t):
    d = b - a
    c0, c1, c2, c3 = a, a + d * 0.4 + bend, b - d * 0.35 + bend * 0.5, b
    u = 1 - t
    pos = c0 * u ** 3 + c1 * 3 * u * u * t + c2 * 3 * u * t * t + c3 * t ** 3
    tan = (c1 - c0) * 3 * u * u + (c2 - c1) * 6 * u * t + (c3 - c2) * 3 * t * t
    return pos, tan.normalized()


# ----------------------------------------------------------------------------- flower heads

def sunflower_head(name, M, parent, rnd):
    objs = []
    disc_mat = principled(f"{name}_seeds", (0.06, 0.035, 0.01), 0.75)
    nt = disc_mat.node_tree
    b = nt.nodes["Principled BSDF"]
    tc = node(disc_mat, "ShaderNodeTexCoord")
    vor = node(disc_mat, "ShaderNodeTexVoronoi")
    vor.inputs["Scale"].default_value = 22
    link(disc_mat, tc.outputs["Object"], vor.inputs["Vector"])
    bp = node(disc_mat, "ShaderNodeBump")
    bp.inputs["Strength"].default_value = 0.6
    bp.inputs["Distance"].default_value = 0.0012
    link(disc_mat, vor.outputs["Distance"], bp.inputs["Height"])
    link(disc_mat, bp.outputs["Normal"], b.inputs["Normal"])
    # Darker centre, a ring of pollen-yellow florets at the rim.
    flat = node(disc_mat, "ShaderNodeVectorMath", operation="MULTIPLY")
    flat.inputs[1].default_value = (1, 1, 0)
    link(disc_mat, tc.outputs["Object"], flat.inputs[0])
    ln = node(disc_mat, "ShaderNodeVectorMath", operation="LENGTH")
    link(disc_mat, flat.outputs["Vector"], ln.inputs[0])
    ramp = node(disc_mat, "ShaderNodeValToRGB")
    e = ramp.color_ramp.elements
    e[0].position, e[0].color = 0.0, (0.05, 0.05, 0.012, 1)
    e[1].position, e[1].color = 0.6, (0.05, 0.022, 0.006, 1)
    e3 = ramp.color_ramp.elements.new(0.93)
    e3.color = (0.22, 0.1, 0.01, 1)
    link(disc_mat, ln.outputs["Value"], ramp.inputs["Fac"])
    link(disc_mat, ramp.outputs["Color"], b.inputs["Base Color"])
    bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=24, radius=1)
    d = bpy.context.active_object
    d.name = f"{name}_disc"
    d.matrix_world = M @ Matrix.Translation((0, 0, 0.004)) @ Matrix.Diagonal((0.036, 0.036, 0.011, 1))
    d.data.materials.append(disc_mat)
    for p in d.data.polygons:
        p.use_smooth = True
    d.parent = parent
    d.matrix_parent_inverse = parent.matrix_world.inverted() if parent else Matrix()
    objs.append(d)

    petals = Sheet()
    for ring, (n, th, r0, L) in enumerate([(21, 0.1, 0.03, 0.05), (21, -0.06, 0.032, 0.046)]):
        for k in range(n):
            phi = (k + 0.5 * ring) / n * 2 * math.pi + rnd.uniform(-0.05, 0.05)
            v, f, uv = petal(L * rnd.uniform(0.9, 1.08), 0.016 * rnd.uniform(0.85, 1.1), cup=0.35, curl=rnd.uniform(-0.12, 0.05),
                             peak=0.45, twist=rnd.uniform(-0.25, 0.25), ruffle=0.04, rnd=rnd)
            petals.add(v, f, uv, M @ place(phi, th + rnd.uniform(-0.08, 0.08), r0))
    p = petals.build(f"{name}_petals", petal_mat(f"{name}_ray", (0.85, 0.45, 0.01), (0.95, 0.62, 0.03), edge=(0.98, 0.7, 0.08)))
    sep = Sheet()
    for k in range(16):
        v, f, uv = petal(0.028, 0.012, cup=0.3, curl=-0.1, peak=0.4, rnd=rnd)
        sep.add(v, f, uv, M @ place(k / 16 * 2 * math.pi, -0.5, 0.025, lift=-0.006))
    s = sep.build(f"{name}_sepals", leaf_mat(f"{name}_sepal"))
    for o in (p, s):
        o.parent = parent
    return objs + [p, s]


def tulip_head(name, M, parent, rnd, color):
    pet = Sheet()
    for k in range(6):
        inner = k % 2
        v, f, uv = petal(0.066 * (0.94 if inner else 1.0), 0.058, nu=12, nv=8, cup=0.85, curl=0.14, peak=0.66, round_tip=0.95,
                         base=0.45, rnd=rnd)
        pet.add(v, f, uv, M @ place(k / 6 * 2 * math.pi + rnd.uniform(-0.06, 0.06), math.radians(78 + 6 * inner), 0.004 + 0.002 * (1 - inner)))
    base, tip, edge = color
    o = pet.build(f"{name}_petals", petal_mat(f"{name}_mat", base, tip, edge=edge, translucency=0.4, sheen=0.35), solid=0.0009)
    o.parent = parent
    return [o]


def lily_head(name, M, parent, rnd, bud=False):
    objs = []
    pet = Sheet()
    for k in range(6):
        if bud:
            v, f, uv = petal(0.07, 0.022, nu=12, cup=0.8, curl=0.04, peak=0.45, rnd=rnd)
            th = math.radians(84)
        else:
            v, f, uv = petal(0.085 * rnd.uniform(0.95, 1.05), 0.028 if k % 2 else 0.024, nu=14, cup=0.35, curl=-0.42,
                             tip=-0.15, peak=0.4, ruffle=0.03 if k % 2 else 0.0, rnd=rnd)
            th = math.radians(42)
        pet.add(v, f, uv, M @ place(k / 6 * 2 * math.pi + rnd.uniform(-0.05, 0.05), th, 0.003))
    if bud:
        mat = petal_mat(f"{name}_budmat", (0.35, 0.5, 0.2), (0.85, 0.55, 0.62), translucency=0.3)
    else:
        mat = petal_mat(f"{name}_mat", (0.9, 0.85, 0.75), (0.97, 0.93, 0.92), edge=(0.98, 0.97, 0.96),
                        stripe=(0.78, 0.08, 0.32), spots=(0.4, 0.02, 0.1), translucency=0.35, sheen=0.3)
    o = pet.build(f"{name}_petals", mat, solid=0.0008)
    o.parent = parent
    objs.append(o)
    if not bud:
        anther = principled(f"{name}_pollen", (0.35, 0.09, 0.02), 0.8)
        filament = principled(f"{name}_filament", (0.55, 0.62, 0.35), 0.5)
        for k in range(7):
            phi = k / 6 * 2 * math.pi + 0.3
            a = M @ Vector((0, 0, 0.004))
            reach = 0.06 if k < 6 else 0.065
            b = M @ Vector((math.cos(phi) * 0.018 * (k < 6), math.sin(phi) * 0.018 * (k < 6), reach))
            objs.append(stem(f"{name}_fil{k}", a, b, (M.to_3x3() @ Vector((math.cos(phi), math.sin(phi), 0))) * 0.01,
                             0.0007, parent, filament))
            bpy.ops.mesh.primitive_uv_sphere_add(segments=16, ring_count=8, radius=1, location=b)
            an = bpy.context.active_object
            an.name = f"{name}_anther{k}"
            an.scale = (0.0018, 0.0018, 0.0055) if k < 6 else (0.0025, 0.0025, 0.0025)
            an.rotation_euler = (rnd.uniform(0, 3), rnd.uniform(0, 3), 0)
            an.data.materials.append(anther if k < 6 else filament)
            an.parent = parent
            objs.append(an)
    return objs


def rose_head(name, M, parent, rnd, color):
    pet = Sheet()
    N = 30
    for k in range(N):
        q = k / (N - 1)
        L = 0.014 + 0.026 * q ** 0.8
        theta = math.radians(88 - 52 * q ** 1.4)
        v, f, uv = petal(L, L * (1.25 + 0.2 * q), nu=10, nv=8, cup=0.95 - 0.45 * q, curl=0.25 - 0.3 * q,
                         tip=-0.25 * q ** 2, peak=0.72, round_tip=1.0, base=0.4, ruffle=0.02 + 0.03 * q, rnd=rnd)
        pet.add(v, f, uv, M @ place(k * 2.39996 + rnd.uniform(-0.1, 0.1), theta, 0.0015 + 0.007 * q, lift=0.004 * (1 - q)))
    base, tip, edge = color
    o = pet.build(f"{name}_petals", petal_mat(f"{name}_mat", base, tip, edge=edge, translucency=0.3, sheen=0.6, rough=0.5),
                  solid=0.0009, subsurf=2)
    o.parent = parent
    sep = Sheet()
    for k in range(5):
        v, f, uv = petal(0.026, 0.008, cup=0.3, curl=-0.25, peak=0.3, rnd=rnd)
        sep.add(v, f, uv, M @ place(k / 5 * 2 * math.pi, -0.6, 0.006, lift=0.002))
    s = sep.build(f"{name}_sepals", leaf_mat(f"{name}_sepal"))
    s.parent = parent
    return [o, s]


# ----------------------------------------------------------------------------- bouquets

VASE_ROOT = bpy.data.objects.get("ceramic_vase_03_root")


def vase_mouth():
    bpy.context.view_layer.update()
    pts = []
    for o in VASE_ROOT.children_recursive:
        if o.type == "MESH":
            pts += [o.matrix_world @ Vector(c) for c in o.bound_box]
    top = max(p.z for p in pts)
    cx = sum(p.x for p in pts) / len(pts)
    cy = sum(p.y for p in pts) / len(pts)
    return Vector((cx, cy, top))


MOUTH = vase_mouth()
BOUQUETS = {}
HEADS = {}      # kind -> world positions of the flower heads (butterflies land on them)


def bouquet(kind, heads, rnd):
    """heads: list of (dx, dz, dy, facing tilt). Builds stems from inside the vase to each head."""
    root = empty(f"bouquet_{kind}", (0, 0, 0))
    objs = []
    leaves = Sheet()
    lm = leaf_mat(f"{kind}_leaf", (0.05, 0.14, 0.03) if kind != "tulip" else (0.08, 0.17, 0.07))
    for i, (dx, dz, dy, tilt) in enumerate(heads):
        start = MOUTH + Vector((rnd.uniform(-0.012, 0.012), rnd.uniform(-0.01, 0.01), -0.05))
        end = MOUTH + Vector((dx + 0.035, dy, dz))
        bend = Vector((dx * 0.25, -0.02, 0))
        objs.append(stem(f"{kind}_stem{i}", start, end, bend, {"sunflower": 0.0045, "tulip": 0.003, "lily": 0.0028, "rose": 0.0025}[kind], root))
        _, tan = bezier_at(start, end, bend, 1.0)
        # Heads face out along the stem and turn a little towards the camera.
        axis = (tan + Vector((0, -tilt, 0.15))).normalized()
        M = frame(end, axis)
        HEADS.setdefault(kind, []).append(list(end + axis * 0.012))
        name = f"{kind}{i}"
        if kind == "sunflower":
            objs += sunflower_head(name, M, root, rnd)
        elif kind == "tulip":
            cols = [((0.55, 0.02, 0.05), (0.8, 0.05, 0.1), (0.9, 0.3, 0.3)), ((0.7, 0.12, 0.25), (0.95, 0.45, 0.55), (0.98, 0.75, 0.78)),
                    ((0.75, 0.3, 0.05), (0.95, 0.6, 0.1), (0.98, 0.85, 0.4))]
            objs += tulip_head(name, M, root, rnd, cols[i % 3])
        elif kind == "lily":
            objs += lily_head(name, M, root, rnd, bud=i >= 3)
        elif kind == "rose":
            objs += rose_head(name, M, root, rnd, ((0.18, 0.0, 0.01), (0.42, 0.005, 0.03), (0.25, 0.0, 0.015)))
        # Leaves along the stem
        nleaves = {"sunflower": 2, "tulip": 1 if i < 5 else 0, "lily": 4, "rose": 3}[kind]
        for j in range(nleaves):
            t = (0.25 + 0.5 * j / max(1, nleaves - 1)) if kind != "tulip" else 0.08 + 0.05 * j
            pos, tan = bezier_at(start, end, bend, t)
            side = 1 if (i + j) % 2 else -1
            out = tan.cross(Vector((0, 1, 0))).normalized() * side
            if kind == "sunflower":
                v, f, uv = petal(0.11, 0.085, nu=10, nv=8, cup=0.25, curl=-0.2, peak=0.3, fold=0.08, ruffle=0.05, rnd=rnd)
            elif kind == "tulip":
                v, f, uv = petal(0.15, 0.04, nu=14, cup=0.6, curl=-0.3, peak=0.3, twist=0.3 * side, rnd=rnd)
            elif kind == "lily":
                v, f, uv = petal(0.075, 0.016, nu=8, cup=0.3, curl=-0.2, peak=0.4, rnd=rnd)
            else:
                v, f, uv = petal(0.04, 0.026, nu=8, cup=0.2, curl=-0.15, peak=0.45, fold=0.1, ruffle=0.04, rnd=rnd)
            # Leaf along `out`, tipped upward.
            up = (out * 0.75 + tan * 0.65).normalized()
            Ml = Matrix.Translation(pos) @ up.to_track_quat("Y", "Z").to_matrix().to_4x4() @ Matrix.Rotation(rnd.uniform(-0.6, 0.6), 4, "Y")
            leaves.add(v, f, uv, Ml)
    if leaves.v:
        lo = leaves.build(f"{kind}_leaves", lm, root)
        objs.append(lo)
    for o in [root] + objs:
        o.hide_render = True
    BOUQUETS[kind] = [o for o in objs if o.type in ("MESH", "CURVE")]


def make_bouquets():
    if VASE_ROOT is None:
        return
    bouquet("sunflower", [(0.02, 0.33, -0.02, 0.9), (0.12, 0.25, -0.03, 0.7), (-0.06, 0.22, 0.0, 0.8)], random.Random(11))
    bouquet("tulip", [(-0.04, 0.2, 0, 0.3), (0.0, 0.24, -0.01, 0.4), (0.05, 0.22, 0.01, 0.3), (0.08, 0.18, -0.02, 0.4),
                      (0.02, 0.17, -0.03, 0.4), (-0.07, 0.16, -0.01, 0.3), (0.065, 0.13, -0.03, 0.4)], random.Random(12))
    bouquet("lily", [(0.0, 0.3, -0.02, 0.8), (0.1, 0.24, -0.01, 0.7), (-0.07, 0.22, 0.0, 0.7),
                     (0.05, 0.36, 0.0, 0.2), (-0.03, 0.33, 0.01, 0.2)], random.Random(13))
    bouquet("rose", [(0.0, 0.27, -0.02, 0.6), (0.06, 0.24, -0.03, 0.6), (-0.05, 0.23, -0.01, 0.6), (0.07, 0.18, -0.03, 0.6),
                     (0.03, 0.2, -0.04, 0.7), (-0.08, 0.18, 0.0, 0.5), (0.04, 0.31, 0.0, 0.5)], random.Random(14))


make_bouquets()

# ----------------------------------------------------------------------------- the plush bear

def fabric(name, color, pile=1.0):
    """Short-pile plush (minky): soft sheen at grazing angles, fine fibre bump."""
    m = principled(name, color, 0.85)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Sheen Weight"].default_value = 0.8
    b.inputs["Sheen Roughness"].default_value = 0.35
    b.inputs["Specular IOR Level"].default_value = 0.25
    fabric_bump(m, b, pile)
    return m


def fabric_bump(m, b, pile=1.0):
    geo = node(m, "ShaderNodeNewGeometry")
    n1 = node(m, "ShaderNodeTexNoise")
    n1.inputs["Scale"].default_value = 900
    n1.inputs["Detail"].default_value = 2
    link(m, geo.outputs["Position"], n1.inputs["Vector"])
    n2 = node(m, "ShaderNodeTexNoise")
    n2.inputs["Scale"].default_value = 60
    link(m, geo.outputs["Position"], n2.inputs["Vector"])
    add = node(m, "ShaderNodeMath", operation="MULTIPLY_ADD")
    add.inputs[1].default_value = 0.4
    link(m, n2.outputs["Fac"], add.inputs[0])
    link(m, n1.outputs["Fac"], add.inputs[2])
    bp = node(m, "ShaderNodeBump")
    bp.inputs["Strength"].default_value = 0.35 * pile
    bp.inputs["Distance"].default_value = 0.0008
    link(m, add.outputs["Value"], bp.inputs["Height"])
    link(m, bp.outputs["Normal"], b.inputs["Normal"])


ALBEDO = {}   # slot -> linear colour these dynamic surfaces are rendered in (the packer needs it)


def face_fabric(name, slot, frame_obj, size, cid, albedo):
    """Plush whose colour comes from the app (the embroidered face), projected from the front of frame_obj.
    Rendered in the plain fabric colour so its edges match the fabric around it exactly."""
    m = dynamic(name, slot, rough=0.85)
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*albedo, 1)
    ALBEDO[slot] = list(albedo)
    b.inputs["Sheen Weight"].default_value = 0.8
    b.inputs["Sheen Roughness"].default_value = 0.35
    b.inputs["Specular IOR Level"].default_value = 0.25
    fabric_bump(m, b)
    nt = m.node_tree
    # Rewire the (u, v) to a front projection: u = x/size + 0.5, v = z/size + 0.5 in frame_obj's space.
    tc = node(m, "ShaderNodeTexCoord")
    tc.object = frame_obj
    sep = node(m, "ShaderNodeSeparateXYZ")
    link(m, tc.outputs["Object"], sep.inputs["Vector"])
    comb = node(m, "ShaderNodeCombineXYZ")
    for i, axis in ((0, "X"), (1, "Z")):
        mm = node(m, "ShaderNodeMath", operation="MULTIPLY_ADD")
        mm.inputs[1].default_value = 1.0 / size
        mm.inputs[2].default_value = 0.5
        link(m, sep.outputs[axis], mm.inputs[0])
        link(m, mm.outputs["Value"], comb.inputs[i])
    comb.inputs["Z"].default_value = slot / 255.0
    aov = [n for n in nt.nodes if n.bl_idname == "ShaderNodeOutputAOV" and n.aov_name == "dyn"][0]
    link(m, comb.outputs["Vector"], aov.inputs["Color"])
    add_aov(m, "click", value=cid / 255.0)
    return m


BEAR_FUR = (0.30, 0.15, 0.06)        # linear; the app draws the face in the same colour (sRGB ~ 149, 108, 69)
BEAR_LIGHT = (0.62, 0.45, 0.28)      # muzzle, paws, inner ears (sRGB ~ 206, 179, 145)
fur = with_click(fabric("bear_fur", BEAR_FUR), CLICK_BEAR)
fur_light = with_click(fabric("bear_fur_light", BEAR_LIGHT, pile=0.7), CLICK_BEAR)
nose_mat = with_click(principled("bear_nose", (0.015, 0.01, 0.008), 0.25), CLICK_BEAR)

BEAR = empty("bear", (0.46, -0.07, TOP), (0, 0, math.radians(-26)))
BEAR_PARTS, OUTFITS = [], {}


def blob(name, loc, scale, mat, parent, rot=(0, 0, 0), seg=64):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=seg, ring_count=seg // 2, radius=1)
    o = bpy.context.active_object
    o.name = name
    o.location = loc
    o.scale = scale
    o.rotation_euler = rot
    o.data.materials.append(mat)
    for p in o.data.polygons:
        p.use_smooth = True
    o.parent = parent
    return o


def build_bear():
    head_c = Vector((0, 0, 0.172))
    face_frame = empty("bear_face_frame", head_c + Vector((0, -0.05, 0)), (0, 0, 0), BEAR)
    muzzle_c = Vector((0, -0.044, 0.152))
    muzzle_frame = empty("bear_muzzle_frame", muzzle_c + Vector((0, -0.02, 0)), (0, 0, 0), BEAR)
    face_mat = face_fabric("bear_face", FACE_SLOT, face_frame, 0.11, CLICK_BEAR, BEAR_FUR)
    muzzle_mat = face_fabric("bear_muzzle", MUZZLE_SLOT, muzzle_frame, 0.06, CLICK_BEAR, BEAR_LIGHT)

    P = BEAR_PARTS
    P.append(blob("bear_body", (0, 0, 0.068), (0.056, 0.048, 0.068), fur, BEAR))
    P.append(blob("bear_belly", (0, -0.034, 0.062), (0.038, 0.016, 0.046), fur_light, BEAR))
    head = blob("bear_head", head_c, (0.054, 0.05, 0.048), fur, BEAR, seg=96)
    # The front of the head shows the app's embroidered face.
    head.data.materials.append(face_mat)
    for p in head.data.polygons:
        n = p.normal
        if n.y < -0.45 and n.z > -0.55:
            p.material_index = 1
    P.append(head)
    mz = blob("bear_muzzle", muzzle_c, (0.027, 0.02, 0.019), fur_light, BEAR)
    mz.data.materials.append(muzzle_mat)
    for p in mz.data.polygons:
        if p.normal.y < -0.2:
            p.material_index = 1
    P.append(mz)
    P.append(blob("bear_nose", muzzle_c + Vector((0, -0.019, 0.008)), (0.009, 0.006, 0.0065), nose_mat, BEAR, seg=32))
    for s in (-1, 1):
        P.append(blob(f"bear_ear{s}", (s * 0.041, 0.004, 0.212), (0.021, 0.011, 0.02), fur, BEAR, rot=(0, s * -0.45, 0)))
        P.append(blob(f"bear_inner_ear{s}", (s * 0.041, -0.005, 0.211), (0.013, 0.004, 0.012), fur_light, BEAR, rot=(0, s * -0.45, 0)))
        P.append(blob(f"bear_arm{s}", (s * 0.047, -0.024, 0.088), (0.017, 0.018, 0.042), fur, BEAR, rot=(0.75, s * -0.22, 0)))
        P.append(blob(f"bear_leg{s}", (s * 0.034, -0.045, 0.024), (0.023, 0.045, 0.022), fur, BEAR, rot=(0.12, 0, s * -0.12)))
        P.append(blob(f"bear_paw{s}", (s * 0.039, -0.089, 0.027), (0.016, 0.004, 0.016), fur_light, BEAR, rot=(0.12, 0, s * -0.12)))
    return head_c, muzzle_c


HEAD_C, MUZZLE_C = build_bear()


def build_outfits():
    hc = HEAD_C
    # Headphones: matte band over the head, leather cushions.
    band_mat = with_click(principled("hp_band", (0.02, 0.02, 0.022), 0.55), CLICK_BEAR)
    cup_mat = with_click(principled("hp_cup", (0.75, 0.72, 0.66), 0.35), CLICK_BEAR)
    pad_mat = with_click(principled("hp_pad", (0.03, 0.025, 0.02), 0.6), CLICK_BEAR)
    hp = []
    cu = bpy.data.curves.new("hp_band", "CURVE")
    cu.dimensions = "3D"
    cu.bevel_depth = 0.004
    cu.bevel_resolution = 4
    sp = cu.splines.new("POLY")
    pts = []
    for k in range(25):
        a = math.pi * k / 24
        pts.append(hc + Vector((-math.cos(a) * 0.061, 0.016, math.sin(a) * 0.058)))
    sp.points.add(len(pts) - 1)
    for p, c in zip(sp.points, pts):
        p.co = (*c, 1)
    o = bpy.data.objects.new("hp_band", cu)
    scene.collection.objects.link(o)
    cu.materials.append(band_mat)
    o.parent = BEAR
    o.scale = (1, 1, 1)
    hp.append(o)
    for s in (-1, 1):
        c = cyl(f"hp_cup{s}", 0.021, 0.014, hc + Vector((s * 0.062, 0.006, -0.004)), cup_mat, verts=64, rot=(0, math.pi / 2, 0), bevel=0.002, parent=BEAR)
        p = cyl(f"hp_pad{s}", 0.019, 0.008, hc + Vector((s * 0.053, 0.006, -0.004)), pad_mat, verts=64, rot=(0, math.pi / 2, 0), bevel=0.003, parent=BEAR)
        hp += [c, p]
    OUTFITS["headphones"] = hp

    # Beanie (knitted, with a pompom) and a striped scarf.
    knit = with_click(principled("knit", (0.55, 0.32, 0.03), 0.9), CLICK_BEAR)
    kb = knit.node_tree.nodes["Principled BSDF"]
    kb.inputs["Sheen Weight"].default_value = 0.6
    tc = node(knit, "ShaderNodeNewGeometry")
    wv = node(knit, "ShaderNodeTexWave", wave_type="BANDS", bands_direction="X")
    wv.inputs["Scale"].default_value = 300
    link(knit, tc.outputs["Position"], wv.inputs["Vector"])
    bp = node(knit, "ShaderNodeBump")
    bp.inputs["Strength"].default_value = 0.5
    bp.inputs["Distance"].default_value = 0.001
    link(knit, wv.outputs["Fac"], bp.inputs["Height"])
    link(knit, bp.outputs["Normal"], kb.inputs["Normal"])
    cap = blob("beanie", hc + Vector((0, 0.003, 0.006)), (0.058, 0.054, 0.052), knit, BEAR)
    bm = bmesh.new()
    bm.from_mesh(cap.data)
    bmesh.ops.delete(bm, geom=[v for v in bm.verts if v.co.z < 0.42], context="VERTS")
    bm.to_mesh(cap.data)
    bm.free()
    sol = cap.modifiers.new("solid", "SOLIDIFY")
    sol.thickness = 0.004
    bpy.ops.mesh.primitive_torus_add(major_radius=0.05, minor_radius=0.0075, location=hc + Vector((0, 0.003, 0.028)))
    brim = bpy.context.active_object
    brim.name = "beanie_brim"
    brim.scale = (1.0, 0.93, 1.0)
    brim.data.materials.append(knit)
    for p in brim.data.polygons:
        p.use_smooth = True
    brim.parent = BEAR
    pom = blob("beanie_pom", hc + Vector((0, 0.004, 0.064)), (0.015, 0.015, 0.014), with_click(fabric("pom", (0.8, 0.75, 0.68), pile=2.5), CLICK_BEAR), BEAR)
    scarf_mat = with_click(principled("scarf", (0.45, 0.03, 0.03), 0.9), CLICK_BEAR)
    sb = scarf_mat.node_tree.nodes["Principled BSDF"]
    sb.inputs["Sheen Weight"].default_value = 0.6
    tc = node(scarf_mat, "ShaderNodeNewGeometry")
    wz = node(scarf_mat, "ShaderNodeTexWave", wave_type="BANDS", bands_direction="Z")
    wz.inputs["Scale"].default_value = 60
    link(scarf_mat, tc.outputs["Position"], wz.inputs["Vector"])
    stripes = node(scarf_mat, "ShaderNodeMapRange")
    stripes.inputs["From Min"].default_value = 0.45
    stripes.inputs["From Max"].default_value = 0.55
    link(scarf_mat, wz.outputs["Fac"], stripes.inputs["Value"])
    mx = node(scarf_mat, "ShaderNodeMix", data_type="RGBA")
    link(scarf_mat, stripes.outputs["Result"], mx.inputs["Factor"])
    mx.inputs["A"].default_value = (0.45, 0.03, 0.03, 1)
    mx.inputs["B"].default_value = (0.8, 0.74, 0.62, 1)
    link(scarf_mat, mx.outputs["Result"], sb.inputs["Base Color"])
    wv2 = node(scarf_mat, "ShaderNodeTexWave", wave_type="BANDS", bands_direction="X")
    wv2.inputs["Scale"].default_value = 180
    link(scarf_mat, tc.outputs["Position"], wv2.inputs["Vector"])
    bp2 = node(scarf_mat, "ShaderNodeBump")
    bp2.inputs["Strength"].default_value = 0.4
    bp2.inputs["Distance"].default_value = 0.001
    link(scarf_mat, wv2.outputs["Fac"], bp2.inputs["Height"])
    link(scarf_mat, bp2.outputs["Normal"], sb.inputs["Normal"])
    bpy.ops.mesh.primitive_torus_add(major_radius=0.044, minor_radius=0.012, location=(0, 0, 0.124))
    sc = bpy.context.active_object
    sc.name = "scarf"
    sc.scale = (1.0, 0.95, 0.85)
    sc.data.materials.append(scarf_mat)
    for p in sc.data.polygons:
        p.use_smooth = True
    sc.parent = BEAR
    tail = box("scarf_tail", (0.022, 0.008, 0.07), (0.022, -0.05, 0.09), scarf_mat, bevel=0.003, rot=(0.25, 0.15, 0.1), parent=BEAR)
    OUTFITS["beanie"] = [cap, brim, pom, sc, tail]

    # Bow tie in red satin.
    satin = with_click(principled("satin", (0.35, 0.01, 0.02), 0.28), CLICK_BEAR)
    sat = satin.node_tree.nodes["Principled BSDF"]
    sat.inputs["Sheen Weight"].default_value = 0.4
    bow = []
    for s in (-1, 1):
        bow.append(blob(f"bow{s}", (s * 0.016, -0.047, 0.126), (0.016, 0.006, 0.011), satin, BEAR, rot=(0, s * 0.25, 0), seg=48))
    bow.append(blob("bow_knot", (0, -0.051, 0.126), (0.006, 0.005, 0.008), satin, BEAR, seg=32))
    OUTFITS["bowtie"] = bow

    # Round sunglasses.
    frame_m = with_click(principled("glasses_frame", (0.03, 0.02, 0.015), 0.2), CLICK_BEAR)
    lens_m = with_click(principled("glasses_lens", (0.02, 0.015, 0.01), 0.04), CLICK_BEAR)
    gl = []
    for s in (-1, 1):
        c = hc + Vector((s * 0.02, -0.049, 0.008))
        gl.append(cyl(f"lens{s}", 0.0145, 0.002, c, lens_m, verts=48, rot=(math.pi / 2, 0, s * -0.25), parent=BEAR))
        bpy.ops.mesh.primitive_torus_add(major_radius=0.0148, minor_radius=0.0016, location=c, rotation=(math.pi / 2, 0, s * -0.25))
        t = bpy.context.active_object
        t.name = f"rim{s}"
        t.data.materials.append(frame_m)
        for p in t.data.polygons:
            p.use_smooth = True
        t.parent = BEAR
        gl.append(t)
        gl.append(box(f"temple{s}", (0.002, 0.05, 0.002), hc + Vector((s * 0.046, -0.022, 0.01)), frame_m, rot=(0, 0, s * 0.35), parent=BEAR))
    gl.append(box("bridge", (0.012, 0.002, 0.002), hc + Vector((0, -0.052, 0.012)), frame_m, parent=BEAR))
    OUTFITS["sunglasses"] = gl
    OUTFITS["none"] = []


build_outfits()

for o in BEAR_PARTS + [x for v in OUTFITS.values() for x in v]:
    o.hide_render = True
