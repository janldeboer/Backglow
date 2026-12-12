"""Model the studio at metric scale. Frame 1 is lit, frame 2 is unlit."""

import sys
from pathlib import Path

src = Path(__file__).resolve().parent
sys.path.insert(0, str(src))
from common import (
    OUT,
    bpy,
    camera,
    collection,
    emit,
    link,
    mesh,
    node,
    np,
    object_at,
    render,
    sc,
    surface,
    Vector,
)
from math import sin, cos, pi, radians

sc.name = "Backglow | Studio"
sc.frame_start = 1
sc.frame_end = 2
sc.timeline_markers.new("Backglow ON", frame=1)
sc.timeline_markers.new("Backglow OFF", frame=2)
sc.view_settings.view_transform = "Khronos PBR Neutral"
sc.world.node_tree.nodes["Background"].inputs[0].default_value = (0.016, 0.022, 0.037, 1)
# On mobile the right two thirds of the frame fill the viewport.
cam = camera((0, -2.14, 0.528), (0, 0, 0.191), 58, -1 / 6)


def finish(o, b):
    if b:
        mod = o.modifiers.new("Edge radius", "BEVEL")
        mod.width = b
        mod.segments = 5
        mod.harden_normals = True
    for p in o.data.polygons:
        p.use_smooth = True
    o.modifiers.new("Surface normals", "WEIGHTED_NORMAL")
    return o


def box(name, loc, size, m, b=0.001, r=0):
    a, d, h = [s / 2 for s in size]
    r = min(a, d, r)
    path = []
    for i, (x, y) in enumerate(((1, 1), (-1, 1), (-1, -1), (1, -1))):
        for j in range(13 if r else 1):
            t = (i + j / 12) * pi / 2
            path.append((x * (a - r) + r * cos(t), y * (d - r) + r * sin(t)))
    n = len(path)
    verts = [(x, y, z) for z in (-h, h) for x, y in path]
    faces = [tuple(range(n - 1, -1, -1)), tuple(range(n, 2 * n))]
    faces.extend((i, (i + 1) % n, n + (i + 1) % n, n + i) for i in range(n))
    return finish(mesh(name, verts, faces, m, loc), b)


def lathe(name, loc, profile, m, segments=96):
    verts = []
    faces = []
    for r, z in profile:
        for i in range(segments):
            t = i * 2 * pi / segments
            verts.append((r * cos(t), r * sin(t), z))
    for j in range(len(profile) - 1):
        for i in range(segments):
            idx = j * segments + i
            n = j * segments + (i + 1) % segments
            faces.append((idx, n, n + segments, idx + segments))
    o = mesh(name, verts, faces, m, loc)
    for p in o.data.polygons:
        p.use_smooth = True
    return o


def tube(name, coords, r, m):
    path = bpy.data.curves.new(name, "CURVE")
    path.dimensions = "3D"
    path.resolution_u = 16
    path.bevel_depth = r
    path.bevel_resolution = 5
    spline = path.splines.new("BEZIER")
    spline.bezier_points.add(len(coords) - 1)
    for p, v in zip(spline.bezier_points, coords):
        p.co = v
        p.handle_left_type = p.handle_right_type = "AUTO"
    path.materials.append(m)
    return object_at(name, path)


def area(name, loc, target, w, h, power, rgb):
    light = bpy.data.lights.new(name, "AREA")
    light.shape = "RECTANGLE"
    light.size = w
    light.size_y = h
    light.energy = power
    light.color = rgb
    ob = object_at(name, light, loc)
    ob.rotation_euler = (Vector(target) - ob.location).to_track_quat("-Z", "Y").to_euler()
    return light


def grain(m, p, scale, strength, distance, coordinate="Object"):
    tc = node(m, "TexCoord", (-1390, 0))
    mul = node(m, "VectorMath", (-1180, 0))
    mul.operation = "MULTIPLY"
    mul.inputs[1].default_value = scale
    link(m, tc.outputs[coordinate], mul.inputs[0])
    tex = node(m, "TexNoise", (-953, 0))
    link(m, mul.outputs[0], tex.inputs[0])
    tex.inputs["Scale"].default_value = 1
    tex.inputs["Detail"].default_value = 4
    bump = node(m, "Bump", (-475, -160))
    bump.inputs["Strength"].default_value = strength
    bump.inputs["Distance"].default_value = distance
    link(m, tex.outputs[0], bump.inputs["Height"])
    link(m, bump.outputs[0], p.inputs["Normal"])
    return tex


def palette(m, p, tex, points):
    cr = node(m, "ValToRGB", (-598, 255))
    ramp = cr.color_ramp
    ramp.elements.remove(ramp.elements[1])
    for i, (v, c) in enumerate(points):
        el = ramp.elements.new(v) if i else ramp.elements[0]
        el.position = v
        el.color = (*c, 1)
    link(m, tex.outputs[0], cr.inputs[0])
    link(m, cr.outputs[0], p.inputs["Base Color"])


alum, metal = surface("Silver | bead blasted", (0.58, 0.57, 0.53), 0.81, 0.33)
grain(alum, metal, (2250,) * 3, 0.08, 0.000045)
black, _ = surface("Rubber", (0.004, 0.004, 0.005), 0, 0.57)
graphite, _ = surface("Anodized graphite", (0.032, 0.035, 0.038), 0.75, 0.28)
porcelain, _ = surface("Keycaps | bone", (0.75, 0.74, 0.72), 0.02, 0.37)
collection("01 | Plaster and timber")
wall, p = surface("Fine lime plaster", (0.365, 0.36, 0.35), 0, 0.83)
plaster = grain(wall, p, (535,) * 3, 0.34, 0.00056)
palette(wall, p, plaster, [(0.24, (0.307, 0.304, 0.30)), (0.68, (0.382, 0.376, 0.372))])
box("Rear wall", (0, 0.141, 0.6), (6, 0.04, 4), wall, 0)
wood, p = surface("Oiled black walnut", rough=0.365)
p.inputs["Coat Weight"].default_value = 0.21
p.inputs["Coat Roughness"].default_value = 0.27
tex = grain(wood, p, (8.6, 98, 235), 0.44, 0.00058)
tex.inputs["Distortion"].default_value = 1.54
tex.inputs["Detail"].default_value = 7
palette(
    wood,
    p,
    tex,
    [
        (0.19, (0.035, 0.011, 0.004)),
        (0.39, (0.081, 0.028, 0.013)),
        (0.47, (0.15, 0.058, 0.022)),
        (0.50, (0.094, 0.031, 0.013)),
        (0.63, (0.22, 0.095, 0.044)),
        (0.81, (0.25, 0.114, 0.05)),
    ],
)
box("Walnut desktop", (-0.21, -0.293, -0.021), (2.3, 0.915, 0.042), wood, 0.004)
collection("02 | 27 inch display")
# Machined single-piece bent aluminium base.
prof = [(-0.128, 0.001), (0.019, 0.001)]
for t in np.linspace(-pi / 2, 0, 21)[1:]:
    prof.append((0.019 + 0.026 * cos(t), 0.027 + 0.026 * sin(t)))
prof.extend([(0.045, 0.209), (0.037, 0.209)])
for t in np.linspace(0, -pi / 2, 21):
    prof.append((0.019 + 0.018 * cos(t), 0.027 + 0.018 * sin(t)))
prof.append((-0.128, 0.009))
n = len(prof)
stand = mesh(
    "Bent aluminum foot",
    [(x, y, z) for x in (-0.089, 0.089) for y, z in prof],
    [tuple(reversed(range(n))), tuple(range(n, 2 * n))]
    + [(i, (i + 1) % n, (i + 1) % n + n, i + n) for i in range(n)],
    alum,
)
finish(stand, 0.0015)
box("Hinge", (0, 0.03, 0.19), (0.113, 0.029, 0.073), graphite, 0.006)
tilt = object_at("Panel tilt", None, (0, 0.03, 0.19))
tilt.empty_display_size = 0.035
panel_parts = collection("02a | Tilting panel")
z0 = 0.24
width = 0.602
height = width * 9 / 16
for name, y, w, h, d, r, m, b in [
    ("Housing", 0.009, width + 0.019, height + 0.019, 0.022, 0.009, alum, 0.0015),
    ("Ceramic border", -0.002, width + 0.017, height + 0.017, 0.003, 0.008, black, 0.0007),
]:
    o = box(name, (0, y, z0), (w, h, d), m, b, r)
    o.rotation_euler.x = pi / 2
image = bpy.data.images.load(str(OUT / "Afterglow.png"))
image.pack()
panel, e = emit("Display | Afterglow", 1.35)
texture = node(panel, "TexImage", (-380, 0))
texture.image = image
link(panel, texture.outputs[0], e.inputs[0])
a = width / 2
h = height / 2
screen = mesh(
    "LCD", [(-a, 0, -h), (a, 0, -h), (a, 0, h), (-a, 0, h)], [(0, 1, 2, 3)], panel, (0, -0.00356, z0)
)
uv = screen.data.uv_layers.new()
for i, pair in enumerate(((0, 0), (1, 0), (1, 1), (0, 1))):
    uv.data[i].uv = pair
rails = collection("03 | LED rails and sampled light")
# Average the rendered screen edges in linear light and drive separate emitters.
iw, ih = image.size
px = np.empty(iw * ih * 4, dtype=np.float32)
image.pixels.foreach_get(px)
px = px.reshape((ih, iw, 4))[:, :, :3]
px = np.where(px < 0.04045, px / 12.92, ((px + 0.055) / 1.055) ** 2.4)
for side, edge, size, count in [
    ("North", px[-55:].mean(0), width, 18),
    ("South", px[:55].mean(0), width, 18),
    ("West", px[:, :65].mean(1), height, 10),
    ("East", px[:, -65:].mean(1), height, 10),
]:
    vert = side in ("West", "East")
    x0 = {"West": -a + 0.009, "East": a - 0.009}.get(side, 0)
    zz = z0 + {"North": h - 0.009, "South": -h + 0.009}.get(side, 0)
    box(
        side + " | channel",
        (x0, 0.021, zz),
        (0.01 if vert else size, 0.002, size - 0.028 if vert else 0.01),
        black,
        0.0004,
    )
    for j, part in enumerate(np.array_split(edge, count)):
        d = (j + 0.5 - count / 2) * (size - 0.024) / count
        x = x0 + (0 if vert else d)
        z = zz + (d if vert else 0)
        rgb = part.mean(axis=0)
        value = max(rgb)
        rgb = (rgb / max(value, 1e-8)) ** 1.7
        power = 0.064 * min(1.4, (value / 0.18) ** 0.50)
        led = area(
            side + " | %02d" % (j + 1),
            (x, 0.024, z),
            (x + x0 * 0.13, 0.16, z + (zz - z0) * 0.24),
            0.006 if vert else 0.03,
            0.03 if vert else 0.006,
            power,
            tuple(rgb),
        )
        led.keyframe_insert(data_path="energy", frame=1)
        led.energy = 0
        led.keyframe_insert(data_path="energy", frame=2)

# Pivot the housing, screen and LED array together around the fixed hinge.
for part in (*panel_parts.objects, *rails.objects):
    part.parent = tilt
    part.location -= tilt.location
tilt.rotation_euler.x = radians(-10)

collection("04 | Desktop computer")
box("Vent", (0.295, -0.06, 0.004), (0.115, 0.115, 0.008), black, 0.001, 0.04)
box("Unibody", (0.295, -0.06, 0.0275), (0.127, 0.127, 0.046), alum, 0.002, 0.023)
for x in [0.26, 0.277]:
    box("USB C", (x, -0.12351, 0.026), (0.009, 0.001, 0.0035), black, 0.00047)
    box("Contact", (x, -0.1241, 0.026), (0.006, 0.0004, 0.0007), graphite, 0.0001)
for x, r, mat in [(0.329, 0.0021, black), (0.341, 0.00068, emit("Status", 1.82)[0])]:
    port = lathe(
        "Jack" if r > 0.001 else "Indicator",
        (x, -0.12353, 0.026),
        [(r, 0), (r, 0.00034), (0, 0.00034)],
        mat,
        36,
    )
    port.rotation_euler.x = pi / 2
tube(
    "Display link",
    [
        (0.045, 0.022, 0.19),
        (0.063, 0.06, 0.073),
        (0.086, 0.061, 0.02),
        (0.106, 0.066, 0.005),
        (0.12, 0.067, 0.00245),
        (0.16, 0.069, 0.00245),
        (0.218, 0.081, 0.00245),
        (0.246, 0.085, 0.00245),
        (0.269, 0.081, 0.003),
        (0.297, 0.003, 0.021),
    ],
    0.0024,
    black,
)
collection("05 | Light shaping")
area("Twilight", (-0.65, -0.48, 0.9), (0, -0.1, 0.12), 0.76, 0.94, 0.75, (0.51, 0.7, 1))
area("Studio softbox", (0.9, -0.35, 0.61), (0.06, -0.18, 0.05), 0.47, 0.73, 1.42, (1, 0.72, 0.48))
area("Front bounce", (-0.34, -1.37, 0.35), (0, 0, 0.18), 1, 0.6, 1.8, (0.68, 0.78, 1))
area(
    "Desk | overhead bounce", (-0.08, -0.32, 0.42), (0, -0.25, 0), 0.55, 0.28, 0.385, (0.85, 0.89, 1)
).spread = 1.33
area("Desk | edge", (-0.46, -0.145, 0.32), (-0.32, -0.21, 0), 0.28, 0.064, 0.36, (1, 0.72, 0.48)).spread = 1.2
area(
    "Desk | low reflector", (0.04, -0.73, 0.14), (0.1, -0.11, 0.03), 0.65, 0.074, 0.117, (1, 0.88, 0.79)
).spread = 1.02
collection("06 | Wireless keyboard")
ky = -0.246
kx = 0
box("Rubber sheet", (kx, ky, 0.0014), (0.274, 0.105, 0.0028), black, 0.001, 0.005)
box("Keyboard | milled aluminum", (kx, ky, 0.0058), (0.28, 0.114, 0.0085), alum, 0.0015, 0.008)
ink, _ = surface("Key legends", (0.085, 0.075, 0.075), 0, 0.54)


def glyph(text, x, y, z, size):
    data = bpy.data.curves.new("Legend", "FONT")
    data.body = text
    data.align_x = "CENTER"
    data.align_y = "CENTER"
    data.size = size
    data.materials.append(ink)
    object_at("Key | " + text, data, (x, y, z))


layout = [
    [("esc", 1.25)] + [("F" + str(i), 1) for i in range(1, 13)] + [("", 1.25)],
    list("`1234567890-=") + [("delete", 1.5)],
    [("tab", 1.5)] + list("QWERTYUIOP[]") + [("|", 1)],
    [("caps lock", 1.75)] + list("ASDFGHJKL;'") + [("return", 1.75)],
    [("shift", 2.25)] + list("ZXCVBNM,./") + [("shift", 2.25)],
    ["fn", "ctrl", "alt", ("cmd", 1.25), ("", 6), ("cmd", 1.25), "alt", "<", "^", ">"],
]
for row, keys in enumerate(layout):
    keys = [key if type(key) == tuple else (key, 1) for key in keys]
    start = kx - 0.135
    y = ky + (0.0465 if row == 0 else 0.031 - (row - 1) * 0.01865)
    pitch = 0.27 / sum(k[1] for k in keys)
    for symbol, u in keys:
        w = u * pitch
        x = start + w / 2
        start += w
        depth = 0.010 if row == 0 else 0.0168
        box("Switch", (x, y, 0.0101), (w - 0.001, depth + 0.0007, 0.00065), graphite, 0.00024, 0.0023)
        box("Cap " + symbol, (x, y, 0.0118), (w - 0.0017, depth, 0.0034), porcelain, 0.0006, 0.0023)
        if symbol:
            glyph(symbol, x, y, 0.01352, 0.0048 if len(symbol) == 1 else 0.00265)
collection("07 | Mouse")
mousecoat, mc = surface("Opal glass", (0.82, 0.83, 0.8), 0.05, 0.24)
mc.inputs["Coat Weight"].default_value = 0.5
mc.inputs["Coat Roughness"].default_value = 0.125
mx, my = 0.186, -0.233
for hh, mat in [(0.002, black), (0.0055, alum)]:
    box("Mouse base", (mx, my, hh), (0.053, 0.102, 0.004), mat, 0.0019, 0.024).rotation_euler.z = -0.18
vs = []
faces = []
for j in range(33):
    q = j / 32 * pi / 2
    for i in range(80):
        a = i * pi / 40
        x = 0.0285 * np.sign(cos(a)) * abs(cos(a)) ** 0.744 * cos(q)
        y = 0.055 * np.sign(sin(a)) * abs(sin(a)) ** 0.744 * cos(q)
        vs.append((x, y, 0.0064 + 0.016 * sin(q) * (1 + y * 4)))
        if j > 0:
            b = j * 80 + i
            c = j * 80 + (i + 1) % 80
            faces.append((b - 80, c - 80, c, b))
mouse = mesh("Mouse | seamless shell", vs, faces, mousecoat, (mx, my, 0))
for f in mouse.data.polygons:
    f.use_smooth = True
mouse.rotation_euler.z = -0.18
collection("08 | Stoneware")
cup, p = surface("Basalt glaze", (0.052, 0.053, 0.049), 0, 0.31)
p.inputs["Coat Weight"].default_value = 0.28
speckle = grain(cup, p, (830,) * 3, 0.33, 0.00016)
palette(
    cup,
    p,
    speckle,
    [(0.22, (0.012, 0.013, 0.012)), (0.42, (0.036, 0.039, 0.037)), (0.74, (0.066, 0.066, 0.059))],
)
cx, cy = -0.325, -0.158
profile = [
    (0, 0.002),
    (0.024, 0.002),
    (0.0245, 0.0001),
    (0.029, 0.0001),
    (0.031, 0.002),
    (0.0315, 0.005),
    (0.034, 0.009),
    (0.036, 0.015),
    (0.037, 0.022),
    (0.041, 0.078),
    (0.041, 0.08),
    (0.0405, 0.081),
    (0.039, 0.0814),
    (0.0378, 0.081),
    (0.037, 0.08),
    (0.037, 0.078),
    (0.033, 0.023),
    (0.031, 0.015),
    (0.024, 0.011),
    (0, 0.011),
]
cupbody = lathe("Thrown cup", (cx, cy, 0), profile, cup)
sub = cupbody.modifiers.new("Soft glaze", "SUBSURF")
sub.levels = 2
sub.render_levels = 2
tube(
    "Handle",
    [
        (cx - x, cy + 0.18 * x, z)
        for x, z in [
            (0.036, 0.064),
            (0.053, 0.069),
            (0.066, 0.06),
            (0.065, 0.043),
            (0.051, 0.026),
            (0.034, 0.022),
        ]
    ],
    0.0053,
    cup,
)
coffee, cp = surface("Espresso", (0.024, 0.007, 0.002), 0, 0.09)
cp.inputs["IOR"].default_value = 1.33
lathe("Coffee", (cx, cy, 0), [(0, 0.073), (0.035, 0.073), (0.0366, 0.0735)], coffee)
sc.frame_set(1)
render("Backglow", 2560, 2, 64)
sc.frame_set(2)
render("Backglow-off", 2560, 2, 64, save=False)
