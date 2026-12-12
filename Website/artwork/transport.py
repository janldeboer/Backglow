"""Bake the static room, separate LED light paths and LCD reflections in Cycles."""

import os
from pathlib import Path
import bpy
import numpy as np
from bpy_extras.object_utils import world_to_camera_view

import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from strip import install

lights = install()
out = Path(os.environ["DEST"]).resolve() / "transport"
out.mkdir(exist_ok=True)
sc = bpy.context.scene
sc.frame_set(2)
prefs = bpy.context.preferences.addons["cycles"].preferences
if "METAL" in [item[0] for item in prefs.get_device_types(bpy.context)]:
    prefs.compute_device_type = "METAL"
    prefs.refresh_devices()
    for dev in prefs.devices:
        dev.use = dev.type == "METAL"
    sc.cycles.device = "GPU" if any(dev.use for dev in prefs.devices) else "CPU"
else:
    sc.cycles.device = "CPU"
sc.render.use_persistent_data = True
sc.render.image_settings.file_format = "OPEN_EXR"
sc.render.image_settings.color_depth = "32"
sc.render.filepath = str(out / "pass.exr")
lcd = bpy.data.objects["LCD"]
coords = [world_to_camera_view(sc, sc.camera, lcd.matrix_world @ v.co) for v in lcd.data.vertices]
np.save(out / "lcd", [(v.x, 1 - v.y) for v in coords])
emission = next(n for n in lcd.active_material.node_tree.nodes if n.type == "EMISSION")
emission.inputs[1].default_value = 0


def bake(name, width, samples):
    if (out / (name + ".npy")).exists():
        return
    print(name, flush=True)
    sc.render.resolution_x = width
    sc.render.resolution_y = width // 2
    sc.cycles.samples = samples
    bpy.ops.render.render(write_still=True)
    img = bpy.data.images.load(sc.render.filepath, check_existing=False)
    buf = np.empty(width * width * 2, np.float32)
    img.pixels.foreach_get(buf)
    np.save(out / name, buf.reshape(-1, width, 4)[::-1, :, :3].copy())
    bpy.data.images.remove(img)


bake("room", 1920, 56)
sc.world.node_tree.nodes["Background"].inputs[1].default_value = 0
for light in bpy.data.lights:
    light.animation_data_clear()
    light.energy = 0
bpy.data.objects["Indicator"].hide_render = True
if "--panel-only" not in sys.argv:
    for i, light in enumerate(lights):
        light.energy = 0.032
        bake(f"led{i}", 768, 10)
        light.energy = 0

# Isolate eight emissive rectangles. Reuse the real tilt, shader and LCD surface.
sc.render.filepath = str(out / "reflection.exr")
lcd.visible_camera = False
material = lcd.active_material
material.node_tree.links.remove(emission.inputs[0].links[0])
emission.inputs[0].default_value = (1, 1, 1, 1)
emission.inputs[1].default_value = 1.35
original = lcd.location.copy()
lcd.scale = (0.25, 1, 0.5)
for i in range(8):
    lcd.location.x = original.x + (i % 4 - 1.5) * 0.602 / 4
    lcd.location.z = original.z + (i // 4 - 0.5) * 0.602 * 9 / 32
    bake(f"panel{i}", 896, 24)
