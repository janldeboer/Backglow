"""Small scene construction helpers for Blender 5.3."""

from pathlib import Path
import os
import bpy
import numpy as np
from mathutils import Vector

OUT = Path(os.environ.get("DEST", ".")).resolve()
OUT.mkdir(parents=True, exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
sc.render.engine = "CYCLES"
sc.render.image_settings.file_format = "PNG"
sc.render.image_settings.color_mode = "RGB"
sc.render.resolution_percentage = 100
sc.render.use_file_extension = True
sc.cycles.max_bounces = 5
sc.cycles.diffuse_bounces = 2
sc.cycles.glossy_bounces = 3
sc.cycles.use_denoising = True
sc.cycles.use_adaptive_sampling = True
sc.cycles.adaptive_threshold = 0.012
sc.world = bpy.data.worlds.new("Atmosphere")
sc.world.use_nodes = True
prefs = bpy.context.preferences.addons["cycles"].preferences
if "METAL" in [item[0] for item in prefs.get_device_types(bpy.context)]:
    prefs.compute_device_type = "METAL"
    prefs.refresh_devices()
    for dev in prefs.devices:
        dev.use = dev.type == "METAL"
    if any(d.use for d in prefs.devices):
        sc.cycles.device = "GPU"


def collection(name):
    global group
    group = bpy.data.collections.new(name)
    sc.collection.children.link(group)
    return group


collection("Camera")


def object_at(name, data, location=(0, 0, 0)):
    ob = bpy.data.objects.new(name, data)
    group.objects.link(ob)
    ob.location = location
    return ob


def mesh(name, verts, faces, mat=None, loc=(0, 0, 0)):
    data = bpy.data.meshes.new(name)
    data.from_pydata(verts, [], faces)
    data.update()
    if mat:
        data.materials.append(mat)
    return object_at(name, data, loc)


def camera(location, target, lens, shift=0):
    data = bpy.data.cameras.new("Lens")
    data.lens = lens
    data.shift_x = shift
    data.clip_start = 0.01
    data.clip_end = 5000
    sc.camera = ob = object_at("Camera", data, location)
    ob.rotation_euler = (Vector(target) - ob.location).to_track_quat("-Z", "Y").to_euler()
    return ob


def node(mat, kind, xy):
    n = mat.node_tree.nodes.new("ShaderNode" + kind)
    n.location = xy
    return n


def link(mat, output, inp):
    mat.node_tree.links.new(output, inp)


def surface(name, color=(0.2, 0.2, 0.2), metal=0, rough=0.45):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    p = m.node_tree.nodes["Principled BSDF"]
    p.inputs["Base Color"].default_value = (*color, 1)
    p.inputs["Roughness"].default_value = rough
    p.inputs["Metallic"].default_value = metal
    m.diffuse_color = (*color, 1)
    return m, p


def emit(name, strength):
    m, p = surface(name)
    m.node_tree.nodes.remove(p)
    e = node(m, "Emission", (0, 0))
    e.inputs[1].default_value = strength
    link(m, e.outputs[0], m.node_tree.nodes["Material Output"].inputs[0])
    return m, e


def render(name, width, ratio, samples, save=True):
    sc.render.resolution_x = int(os.environ.get("WIDTH", width))
    sc.render.resolution_y = round(sc.render.resolution_x / ratio)
    sc.cycles.samples = int(os.environ.get("SAMPLES", samples))
    sc.render.filepath = "//" + name + ".png"
    if save:
        for screen in bpy.data.screens:
            for area in screen.areas:
                if area.type == "VIEW_3D":
                    area.spaces.active.region_3d.view_perspective = "CAMERA"
                    area.spaces.active.overlay.show_overlays = False
                    area.spaces.active.shading.color_type = "MATERIAL"
        bpy.context.preferences.filepaths.save_version = 0
        bpy.ops.wm.save_as_mainfile(
            filepath=str(OUT / (name + ".blend")), compress=True, relative_remap=False
        )
    sc.render.filepath = str(OUT / (name + ".png"))
    print("Rendering", name, sc.cycles.device, flush=True)
    bpy.ops.render.render(write_still=True)
