"""Model and render the original landscape that plays on the monitor."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from common import bpy, camera, collection, emit, link, mesh, node, np, render, sc, surface

sc.name = "Afterglow | Lake"
sc.view_settings.view_transform = "Standard"
sc.world.node_tree.nodes["Background"].inputs[0].default_value = (0.025, 0.075, 0.15, 1)
camera((0, 0, 3.8), (0, 100, 10), 36)
rng = np.random.default_rng(108)


def noise(x, y):
    # Smooth value noise on a periodic grid
    a = rng.random((512, 512)).astype("f") - 0.5
    i, j = np.floor(x).astype("i"), np.floor(y).astype("i")
    u, v = x - i, y - j
    u = u * u * (3 - 2 * u)
    v = v * v * (3 - 2 * v)

    def row(j):
        return a[j % 512, i % 512] * (1 - u) + a[j % 512, (i + 1) % 512] * u

    return row(j) * (1 - v) + row(j + 1) * v


def fbm(x, y, n):
    return sum(noise(x * 2**k, y * 2**k) * 0.53**k for k in range(n))


def sky():
    collection("Sky | stratocumulus and solar disk")
    w, h = 2640, 900
    x, z = np.meshgrid(np.linspace(-0.75, 0.75, w, dtype="f"), np.linspace(-0.045, 0.465, h, dtype="f"))
    xx = x - 0.222
    zz = z - 0.066
    r = np.hypot(xx, zz)
    # Vertical optical depth, long slanted streaks and anisotropic aureole
    vapour = fbm(x * 4, z * 13, 5)
    n = fbm(x * 5 + vapour * 0.4, (z + vapour * 0.022 - x * 0.083) * 31, 7)
    cloud = np.clip((n - 0.09) * 3.1, 0, 1) * np.clip(z * 25, 0, 1)
    deep = np.clip((0.38 - x) * 0.66, 0, 0.7)
    air = np.exp(-np.maximum(0, z + 0.045 * vapour) * (8 + deep * 7))
    red = np.exp(-np.hypot(xx * 1.08, zz * 1.85) * 4.6)
    disk = np.clip((0.017 - r) * 2700 + 0.5, 0, 1)
    rgb = np.zeros((h, w, 4), dtype="f")
    for i, (base, horizon, sunset, sun, tint) in enumerate(
        zip(
            (0.002, 0.115, 0.39),
            (0.56, 0.59, 0.63),
            (1.6, 0.38, 0.04),
            (1, 0.57, 0.125),
            (0.87, 0.147, 0.028),
        )
    ):
        c = base + air * (horizon - base)
        c = c * (1 - red * 0.96) + red * sunset
        c = c * (1 - cloud * 0.83) + cloud * (tint * red * 2.7 + 0.047)
        c += sun * (np.exp(-r * 22) * 1.8 + np.exp(-r * 100) * 3 + disk * 13)
        amber = np.clip((x - 0.06) * 2.3, 0, 1)
        rgb[:, :, i] = c * (1 - amber) + amber * (0.39 + air * 0.98 + cloud * 0.62) * (1.36, 0.355, 0.042)[i]
    rgb[:, :, 3] = 1
    img = bpy.data.images.new("Dusk | procedural sky", w, h, float_buffer=True)
    img.colorspace_settings.name = "Non-Color"
    img.pixels.foreach_set(rgb.ravel())
    img.pack()
    m, e = emit("Evening sky", 1)
    tex = node(m, "TexImage", (-390, 0))
    tex.image = img
    link(m, tex.outputs[0], e.inputs[0])
    ob = mesh(
        "Sky", [(-750, 1000, -45), (750, 1000, -45), (750, 1000, 465), (-750, 1000, 465)], [(0, 1, 2, 3)], m
    )
    uv = ob.data.uv_layers.new()
    for i, pair in enumerate(((0, 0), (1, 0), (1, 1), (0, 1))):
        uv.data[i].uv = pair


sky()

collection("Alpine ridges | aerial perspective")
for k, depth in enumerate((320, 221, 153, 100, 63, 38)):
    nx, ny = 760, 76
    x, y = np.meshgrid(np.linspace(-0.98, 0.98, nx), np.linspace(-0.16, 0.22, ny))
    u = x / (1 + y)
    peak = 0.155 * (1 - 0.09 * k)
    valley = np.abs(u - 0.22)
    spine = fbm(x * 4 + 10, y * 2, 8)
    ridge = np.abs(y + spine * 0.057)
    h = peak * (0.27 + 1.15 * np.minimum(1, valley * 3.3)) + spine * 0.114 - ridge * 1.33
    h += 0.039 * fbm(x * 15, y * 16, 6) + 0.012 * fbm(x * 61, y * 36, 4)
    h -= np.maximum(0, 0.24 + 0.088 * k - valley) * (0.14 + 0.053 * k)
    h += np.interp(u, [-0.10, 0.10], [0.036 * (1 - k * 0.13), -0.037])
    if k >= 4:
        h = h * 0.51
    verts = np.stack([x, y + 1, h], axis=2) * depth
    dy, dx = np.gradient(h, y[:, 0], x[0])
    sun = np.maximum(0, (-dx * 0.85 - dy * 0.27 + 0.15) / np.sqrt(dx * dx + dy * dy + 1))
    warm = np.clip(
        np.exp(-np.hypot((u - 0.22) * 1.4, h - 0.06) * 4) + np.clip((u - 0.23) * 2.6, 0, 0.7), 0, 1
    )
    mist = np.exp(-np.maximum(h, 0) * 15)
    c = np.empty((ny, nx, 4), dtype="f")
    for i, (cool, rose, light) in enumerate(zip((0.003, 0.241, 0.36), (1, 0.234, 0.021), (1, 0.44, 0.17))):
        haze = (0.58 + mist * 0.6) * (0.63**k)
        c[:, :, i] = haze * (cool * (1 - warm) + rose * warm) + light * sun**2 * (1.15 - k * 0.19) * (
            0.26 + warm
        ) * (np.clip((h - 0.095) * 20, 0, 1) + 0.09)
    c[:, :, 3] = 1
    m, e = emit("Ridge %d | skylight" % (k + 1), 1)
    attr = node(m, "VertexColor", (-255, 0))
    attr.layer_name = "Mist"
    link(m, attr.outputs[0], e.inputs[0])
    faces = [(i, i + 1, i + nx + 1, i + nx) for i in range(nx * (ny - 1)) if (i + 1) % nx]
    ob = mesh("Ridge %02d" % (k + 1), verts.reshape((-1, 3)).tolist(), faces, m)
    col = ob.data.color_attributes.new(name="Mist", type="FLOAT_COLOR", domain="POINT")
    col.data.foreach_set("color", c.reshape(-1))
    if k >= 4:
        # Sparse conifers with three tapering crowns along the foreground slopes.
        trees = []
        tris = []
        for _ in range(19000):
            j, i = rng.integers(0, ny), rng.integers(0, nx)
            bx, by, bz = verts[j, i]
            if bz < 0 or bz > depth * 0.128 or abs(bx / by) > 0.62:
                continue
            ht = rng.uniform(0.16, 0.76)
            for level in range(3):
                radius = ht * (0.11 - 0.023 * level)
                bottom = bz + ht * (0.13 + 0.21 * level)
                a = len(trees)
                trees.extend(
                    [(bx - radius, by, bottom), (bx + radius, by, bottom), (bx, by, bottom + 0.44 * ht)]
                )
                tris.append((a, a + 1, a + 2))
        if tris:
            tm, te = emit("Spruce %d" % k, 1)
            te.inputs[0].default_value = (0.003, 0.018, 0.036, 1)
            mesh("Treeline", trees, tris, tm)
collection("Lake | wind ripples")
m, p = surface("Lake | reflection", (0.74, 0.87, 0.94), 1, 0.047)
tc = node(m, "TexCoord", (-1320, 0))
mul = node(m, "VectorMath", (-1100, 0))
mul.operation = "MULTIPLY"
mul.inputs[1].default_value = (0.48, 2.4, 1)
link(m, tc.outputs["Object"], mul.inputs[0])
tex = node(m, "TexNoise", (-880, 0))
tex.inputs["Scale"].default_value = 2.2
tex.inputs["Detail"].default_value = 3.0
link(m, mul.outputs[0], tex.inputs[0])
b = node(m, "Bump", (-510, 0))
b.inputs["Strength"].default_value = 0.32
b.inputs["Distance"].default_value = 0.021
link(m, tex.outputs[0], b.inputs["Height"])
link(m, b.outputs[0], p.inputs["Normal"])
mesh("Water", [(-500, -10, 0), (500, -10, 0), (500, 700, 0), (-500, 700, 0)], [(0, 1, 2, 3)], m)
render("Afterglow", 1920, 16 / 9, 24)
