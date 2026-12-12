"""Render a scroll-controlled dolly around the right edge of the 27-inch panel."""

import json
import math
import os
from pathlib import Path

import bpy
import numpy as np
from mathutils import Vector

sc = bpy.context.scene
cam = sc.camera
out = Path(os.environ["DEST"]).resolve()
out.mkdir(parents=True, exist_ok=True)
sc.frame_set(1)
unlit = bool(os.getenv("UNLIT"))
sc.render.resolution_x = int(os.getenv("WIDTH", "1024" if unlit else "1280"))
sc.render.resolution_y = sc.render.resolution_x // 2
sc.cycles.samples = int(os.getenv("SAMPLES", "4" if unlit else "5"))
if unlit:
    for i in range(108):
        sc.objects[f"Pixel {i:03}"].data.energy = 0
sc.cycles.max_bounces = 3
sc.cycles.use_denoising = True
sc.render.use_persistent_data = True
prefs = bpy.context.preferences.addons["cycles"].preferences
if "METAL" in [item[0] for item in prefs.get_device_types(bpy.context)]:
    prefs.compute_device_type = "METAL"
    prefs.refresh_devices()
    for dev in prefs.devices:
        dev.use = dev.type == "METAL"
    if any(d.use for d in prefs.devices):
        sc.cycles.device = "GPU"

wall = sc.objects["Rear wall"]
tree = wall.active_material.node_tree
socket = tree.nodes["Material Output"].inputs[0]
original = socket.links[0].from_socket
mix = tree.nodes.new("ShaderNodeMixShader")
clear = tree.nodes.new("ShaderNodeBsdfTransparent")
tree.links.new(original, mix.inputs[1])
tree.links.new(clear.outputs[0], mix.inputs[2])
tree.links.new(mix.outputs[0], socket)
sc.world.node_tree.nodes["Background"].inputs[0].default_value = (0.012, 0.014, 0.019, 1)


def softbox(loc, power, rgb, size):
    light = bpy.data.lights.new("Rear rim", "AREA")
    light.energy, light.color, light.size = power, rgb, size
    ob = bpy.data.objects.new(light.name, light)
    sc.collection.objects.link(ob)
    ob.location = loc
    ob.rotation_euler = (Vector((0, 0, 0.3)) - ob.location).to_track_quat("-Z", "Y").to_euler()


softbox((-0.57, 0.42, 0.68), 2.4, (0.58, 0.79, 1), 0.47)
softbox((0.55, 0.48, 0.18), 0.95, (0.60, 1, 0.88), 0.52)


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
bevel = parts.modifiers.new("Soft edges", "BEVEL")
bevel.width = 0.00007
bevel.segments = 2


# Project each circular lens into the image for the optical bloom pass.
def apertures():
    bpy.context.view_layer.update()
    w, h = sc.render.resolution_x, sc.render.resolution_y
    projection = (
        cam.calc_matrix_camera(bpy.context.evaluated_depsgraph_get(), x=w, y=h)
        @ cam.matrix_world.inverted()
    )
    result = []
    for i in range(108):
        pixel = sc.objects[f"Pixel {i:03}"]
        world = pixel.matrix_world
        axis = world.to_quaternion() @ Vector((0, 0, -1))
        if (cam.location - world.translation).dot(axis) <= 0:
            continue
        coords = []
        for a in np.linspace(0, math.tau, 24, endpoint=False):
            p = projection @ world @ Vector((0.002 * math.cos(a), 0.002 * math.sin(a), 0, 1))
            coords.append(((1 + p.x / p.w) * w / 2, (1 - p.y / p.w) * h / 2))
        result.append((list(pixel.data.color), coords))
    return result


def smooth(x, start=0, end=1):
    v = min(1, max(0, (x - start) / (end - start)))
    return v * v * (3 - 2 * v)


# Keep the focus near the right third on both the wide and the cropped phone view.
def aim(t):
    angle = math.radians(130) * smooth(t, 0, 0.94)
    radius = 2.14 * math.exp(-1.98 * smooth(t, 0.1, 1) ** 1.35)
    x = 0.267 * smooth(t, 0.30, 0.96)
    y = 0.056 * smooth(t, 0.35, 1)
    z = 0.191 + 0.05 * smooth(t, 0, 0.42) + 0.149 * smooth(t, 0.46, 1)
    cam.location = (
        x + radius * math.sin(angle),
        y - radius * math.cos(angle),
        z + radius * (0.15748 + 0.132 * math.sin(math.pi * t)),
    )
    cam.rotation_euler = (Vector((x, y, z)) - cam.location).to_track_quat("-Z", "Y").to_euler()
    # Dissolve the plaster before the camera passes its plane.
    mix.inputs[0].default_value = smooth(t, 0.15, 0.37)
    wall.hide_render = t >= 0.37


# Once the view clears the lit foot the unlit view is the same plate without bloom.
sequence = range(1, 73 if unlit else 97)
if os.getenv("FRAMES"):
    sequence = map(int, os.environ["FRAMES"].split(","))
for index in sequence:
    aim(index / 96)
    sc.render.filepath = str(out / f"{index:03}.png")
    if not unlit:
        (out / f"{index:03}.json").write_text(json.dumps(apertures()))
    print("Rendering", index, sc.cycles.device, flush=True)
    bpy.ops.render.render(write_still=True)
