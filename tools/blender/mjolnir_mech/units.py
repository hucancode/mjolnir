"""The unit meshes nodes are made of, as the engine makes them, one mesh per unit and param shared by every node."""
import bpy

from . import cli

UNITS = ["BOX", "WEDGE", "CYLINDER", "HALF_CYLINDER", "QUARTER_CYLINDER", "CONE", "SPHERE", "PILL_RING"]


def unit_mesh(unit, param):
    name = f"mech.{unit}.{param:g}"
    mesh = bpy.data.meshes.get(name)
    if mesh is None:
        data = cli.run(["unit", unit, repr(float(param)), "raw"])
        mesh = bpy.data.meshes.new(name)
        indices = data["indices"]
        mesh.from_pydata([tuple(v) for v in data["vertices"]], [], [tuple(indices[i:i + 3]) for i in range(0, len(indices), 3)])
        mesh.update()
        mesh.use_fake_user = True
    return mesh
