"""Pack the evaluated studio meshes and the physical LED centers for Three.js."""

import os
import struct
import sys
from pathlib import Path

import bpy
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import contacts

# Numbers are also used by the material shader in materials.js.
materials = [
    "Silver | bead blasted",
    "Rubber",
    "Anodized graphite",
    "Keycaps | bone",
    "Oiled black walnut",
    "Fine lime plaster",
    "Display | Singularity",
    "Status",
    "Key legends",
    "Opal glass",
    "Basalt glaze",
    "Espresso",
]
scene = bpy.context.scene
scene.frame_set(1)
contacts.install(scene, bevel_edges=False)
target = Path(os.environ["DEST"])
target.mkdir(parents=True, exist_ok=True)
vertices = {}
indices = []
# Compact tiny details whose projected width is under a couple of pixels.
for obj in scene.objects:
    if obj.name.startswith("Cap "):
        # Four samples per corner are enough for a key at this distance.
        obj.modifiers.clear()
        points = [v.co.copy() for v in obj.data.vertices][::4]
        n = len(points) // 2
        faces = [list(reversed(range(n))), list(range(n, 2 * n))]
        faces.extend((i, (i + 1) % n, (i + 1) % n + n, i + n) for i in range(n))
        obj.data.clear_geometry()
        obj.data.from_pydata(points, [], faces)
    if obj.name == "Thrown cup":
        obj.modifiers["Soft glaze"].levels = 1
    if obj.type == "CURVE":
        obj.data.resolution_u = 6
        obj.data.bevel_resolution = 2

graph = bpy.context.evaluated_depsgraph_get()
for obj in scene.objects:
    if obj.type not in ("MESH", "CURVE", "FONT") or obj.hide_render:
        continue
    if obj.name.startswith("Switch"):
        continue
    ob = obj.evaluated_get(graph)
    mesh = ob.to_mesh()
    mesh.transform(ob.matrix_world)
    mesh.calc_loop_triangles()
    mat = 14 if obj.name == "Ribbon details" else materials.index(ob.active_material.name)
    if obj.name.startswith("WS2812B"):
        mat = 12
    if "strip" in obj.name:
        mat = 13

    normals = mesh.corner_normals
    for tri in mesh.loop_triangles:
        if obj.name == "Ribbon details":
            mat = 14 + tri.material_index
        for corner in tri.loops:
            xyz = mesh.vertices[mesh.loops[corner].vertex_index].co
            normal = normals[corner].vector
            key = (
                *[round(v * (8000 if mat in (4, 5) else 32767)) for v in xyz],
                *[round(v * 127) for v in normal],
                mat,
            )
            indices.append(vertices.setdefault(key, len(vertices)))
    ob.to_mesh_clear()

print(len(vertices), "vertices,", len(indices) // 3, "triangles")


# Little-endian header, signed positions, normal + material, triangle indices, emitter positions.
data = np.array(list(vertices), dtype=np.int32)
assert np.abs(data[:, :3]).max() <= 32767
assert len(vertices) < 65536
lights = [scene.objects[f"Pixel {i:03}"].matrix_world.translation[:] for i in range(108)]
with (target / "studio.bin").open("wb") as stream:
    stream.write(struct.pack("<II", len(vertices), len(indices)))
    stream.write(data[:, :3].astype("<i2").tobytes())
    stream.write(data[:, 3:].astype("i1").tobytes())
    stream.write(np.asarray(indices, dtype="<u2").tobytes())
    stream.write(np.asarray(lights, dtype="<f4").tobytes())
