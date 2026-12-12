"""Write an editable full Cycles animation, then inspect the strip from behind."""

import os
import sys
from pathlib import Path
import bpy
import numpy as np
from mathutils import Vector

sys.path.insert(0, str(Path(__file__).resolve().parent))
from strip import install

out = Path(os.environ["DEST"]).resolve()
sc = bpy.context.scene
sc.timeline_markers.clear()
sc.frame_end = 240
sc.render.fps = 24
sc.render.resolution_x = 1920
sc.render.resolution_y = 960
sc.render.filepath = "//frames/"
lights = install()
weights = np.load(out / "weights.npy")
assert weights.shape == (sc.frame_end, len(lights), 3)
for i, led in enumerate(lights):
    led.energy = 0.032
    for frame, rgb in enumerate(weights[:, i], 1):
        led.color = rgb
        led.keyframe_insert(data_path="color", frame=frame)

lcd = sc.objects["LCD"]
mat = lcd.active_material
mat.name = "Display | Singularity"
tex = next(n for n in mat.node_tree.nodes if n.type == "TEX_IMAGE")
tex.image = bpy.data.images.load(str(out / "Screen.mp4"))
tex.image_user.frame_duration = 240
tex.image_user.frame_start = 1
tex.image_user.use_auto_refresh = True
tex.image_user.use_cyclic = True
sc.frame_set(1)
bpy.context.preferences.filepaths.save_version = 0
bpy.ops.wm.save_as_mainfile(filepath=str(out / "Backglow-WS2812B.blend"), compress=True)
tex.image.filepath = "//Screen.mp4"
bpy.ops.wm.save_as_mainfile(filepath=str(out / "Backglow-WS2812B.blend"), compress=True)

# Inspection only. Remove the wall and desk accessories, keep the mount and stand.
for ob in sc.objects:
    if ob.name in ("Rear wall", "Display link") or ob.users_collection[0].name[:2] in (
        "04",
        "06",
        "07",
        "08",
    ):
        ob.hide_render = True
sc.camera.location = (0.36, 1.48, 0.47)
sc.camera.data.shift_x = 0
sc.camera.data.lens = 67
sc.camera.rotation_euler = (
    (Vector((0, 0, 0.215)) - sc.camera.location).to_track_quat("-Z", "Y").to_euler()
)
sc.world.node_tree.nodes["Background"].inputs[0].default_value = (0.023, 0.031, 0.048, 1)
for loc, energy in [((-0.4, 0.65, 0.7), 5), ((0.54, 0.48, 0.1), 2)]:
    soft = bpy.data.lights.new("Rear softbox", "AREA")
    soft.energy = energy
    soft.size = 0.65
    ob = bpy.data.objects.new(soft.name, soft)
    sc.collection.objects.link(ob)
    ob.location = loc
    ob.rotation_euler = (Vector((0, 0, 0.24)) - ob.location).to_track_quat("-Z", "Y").to_euler()

# Cycles area lights are invisible to the camera. Show their apertures in this view.
for i, led in enumerate(lights):
    ob = sc.objects[led.name]
    data = bpy.data.meshes.new("Aperture")
    data.from_pydata(
        [(0.002 * np.cos(t), 0.00001, 0.002 * np.sin(t)) for t in np.arange(32) * np.pi / 16],
        [],
        [tuple(range(32))],
    )
    face = bpy.data.objects.new("Aperture", data)
    sc.collection.objects.link(face)
    face.parent, face.location = ob.parent, ob.location
    face.visible_diffuse = face.visible_glossy = face.visible_shadow = False
    m = bpy.data.materials.new("Lens")
    m.use_nodes = True
    e = m.node_tree.nodes.new("ShaderNodeEmission")
    e.inputs[0].default_value = (*led.color, 1)
    e.inputs[1].default_value = 1.5
    m.node_tree.links.new(e.outputs[0], m.node_tree.nodes["Material Output"].inputs[0])
    data.materials.append(m)
sc.render.resolution_x = 2000
sc.render.resolution_y = 1280
sc.cycles.samples = 20
sc.render.filepath = str(out / "Rear.png")
bpy.ops.render.render(write_still=True)
