"""Mount 60 WS2812B packages per metre on the tilted monitor."""

import bpy
import math
from mathutils import Vector

columns, rows = 36, 20
pitch = 1 / 60
# Top left first, clockwise from the viewer, each corner belongs to one zone.
grid = (
    [(c, 0) for c in range(columns)]
    + [(columns - 1, r) for r in range(1, rows)]
    + [(c, rows - 1) for c in reversed(range(columns - 1))]
    + [(0, r) for r in reversed(range(1, rows - 1))]
)


def install():
    rails = bpy.data.collections["03 | LED rails and sampled light"]
    for part in list(rails.objects):
        bpy.data.objects.remove(part, do_unlink=True)
    rails.name = "03 | WS2812B • 60 LED/m"
    tilt = bpy.data.objects["Panel tilt"]
    lcd = bpy.data.objects["LCD"]
    pcb = bpy.data.materials["Rubber"]
    plastic = bpy.data.materials["Keycaps | bone"]

    def attach(name, data, x, y, z):
        ob = bpy.data.objects.new(name, data)
        rails.objects.link(ob)
        ob.parent = tilt
        ob.location = (x, y - tilt.location.y, z + lcd.location.z)
        return ob

    def block(name, w, d, h, material):
        mesh = bpy.data.meshes.new(name)
        mesh.from_pydata(
            [(i * w / 2, j * d / 2, k * h / 2) for k in (-1, 1) for j in (-1, 1) for i in (-1, 1)],
            [],
            [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (1, 3, 7, 5), (3, 2, 6, 7), (2, 0, 4, 6)],
        )
        mesh.materials.append(material)
        return mesh

    # 10 mm ribbon against the rear face at y=20 mm. Short sides omit both corners.
    for sign in (-1, 1):
        attach(
            "Horizontal strip",
            block("PCB", columns * pitch, 0.0005, 0.010, pcb),
            0,
            0.02025,
            sign * (rows - 1) * pitch / 2,
        )
        attach(
            "Vertical strip",
            block("PCB", 0.010, 0.0005, (rows - 2) * pitch, pcb),
            sign * (columns - 1) * pitch / 2,
            0.02025,
            0,
        )
    package = block("5050", 0.005, 0.0016, 0.005, plastic)
    emitters = []
    for i, (col, row) in enumerate(grid):
        x = (col - (columns - 1) / 2) * pitch
        z = ((rows - 1) / 2 - row) * pitch
        attach(f"WS2812B {i:03}", package, x, 0.0213, z)
        light = bpy.data.lights.new(f"Pixel {i:03}", "AREA")
        light.shape = "DISK"
        light.size = 0.004
        light.energy = 0
        ob = attach(light.name, light, x, 0.02215, z)
        ob.rotation_euler.x = math.pi / 2
        emitters.append(ob)
    bpy.context.view_layer.update()
    assert len(emitters) == 108
    for a, b in zip(emitters, emitters[1:] + emitters[:1]):
        pos = a.matrix_world.translation
        assert abs((pos - b.matrix_world.translation).length - pitch) < 1e-6
        axis = a.matrix_world.to_quaternion() @ Vector((0, 0, -1))
        assert axis.y > 0.98 and axis.z < 0 and pos.y < 0.121
    print(
        "LED to wall, perpendicular distance in mm:",
        sorted({round(1000 * (0.121 - ob.matrix_world.translation.y), 2) for ob in emitters}),
    )
    return [ob.data for ob in emitters]
