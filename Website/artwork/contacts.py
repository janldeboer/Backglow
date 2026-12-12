"""Shared small parts for the live and offline views of the LED strip."""

import bpy


def install(sc, bevel_edges=True):
    # Keep small copper contacts and bypass capacitors legible in the close-up.
    def detail_material(name, rgb, metallic):
        mat = bpy.data.materials.new(name)
        mat.use_nodes = True
        p = mat.node_tree.nodes["Principled BSDF"]
        p.inputs["Base Color"].default_value = (*rgb, 1)
        p.inputs["Metallic"].default_value = metallic
        p.inputs["Roughness"].default_value = 0.38
        return mat

    gold = detail_material("Contacts", (0.65, 0.29, 0.088), 0.61)
    tin = detail_material("Solder", (0.44, 0.46, 0.48), 0.7)
    ceramic = detail_material("Capacitors", (0.31, 0.19, 0.09), 0.07)
    vertices, faces, surfaces = [], [], []

    def box(dx, dy, w, h, depth, material):
        start = len(vertices)
        for k in (0, 1):
            for j in (-1, 1):
                for i in (-1, 1):
                    u, v = dx + i * w / 2, dy + j * h / 2
                    if vertical:
                        u, v = v, -u
                    vertices.append(
                        (pos.x + u * 0.001, pos.y + (depth * k - 0.79) * 0.001, pos.z + v * 0.001)
                    )
        for face in [
            (0, 2, 3, 1),
            (4, 5, 7, 6),
            (0, 1, 5, 4),
            (1, 3, 7, 5),
            (3, 2, 6, 7),
            (2, 0, 4, 6),
        ]:
            faces.append(tuple(start + idx for idx in face))
            surfaces.append(material)

    for i in range(108):
        pos = sc.objects[f"WS2812B {i:03}"].location
        vertical = 35 < i < 54 or i > 89
        if i not in (35, 54, 53, 107):
            for off in (-3.15, 0, 3.15):
                box(8.33, off, 2.85, 1.65, 0.05, 0)
        for a in (-1, 1):
            for b in (-1, 1):
                box(a * 2.9, b * 1.35, 1.05, 1, 0.24, 1)
        box(5.1, 0, 1.1, 2.0, 0.68, 2)
        for a in (-1, 1):
            box(5.1, a * 0.88, 1.15, 0.41, 0.71, 1)

    mesh = bpy.data.meshes.new("Ribbon details")
    mesh.from_pydata(vertices, [], faces)
    for mat in (gold, tin, ceramic):
        mesh.materials.append(mat)
    mesh.polygons.foreach_set("material_index", surfaces)
    parts = bpy.data.objects.new(mesh.name, mesh)
    sc.collection.objects.link(parts)
    parts.parent = sc.objects["Panel tilt"]
    if bevel_edges:
        bevel = parts.modifiers.new("Soft edges", "BEVEL")
        bevel.width = 0.00007
        bevel.segments = 2
