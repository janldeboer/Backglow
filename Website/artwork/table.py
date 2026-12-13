"""Bake the entire tabletop from overhead with the studio's contact shadows."""
from pathlib import Path
import os
import bpy
sc = bpy.context.scene
sc.frame_set(1)
for obj in sc.objects:
    if obj.name != "Walnut desktop":
        obj.visible_camera = False
    if obj.type == "LIGHT" and obj.name.startswith("Pixel "):
        obj.data.energy = 0
panel = sc.objects["LCD"].active_material
next(n for n in panel.node_tree.nodes if n.type == "EMISSION").inputs[1].default_value = 0
camera = sc.camera
camera.data.type = "ORTHO"
camera.data.ortho_scale = 2.3
camera.data.shift_x = 0
camera.location = (-.21, -.293, 2)
camera.rotation_euler = (0,0,0)
sc.render.resolution_x = 2560
sc.render.resolution_y = 1024
sc.cycles.samples = 32
sc.render.filepath = str(Path(os.environ["DEST"]).resolve() / "desk.png")
bpy.ops.render.render(write_still=True)
