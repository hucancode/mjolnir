"""The unit meshes nodes are made of, one mesh per unit and param shared by every node: the engine's, standing on its
origin with +Z out, so Blender's snapping seats a node flush on a surface."""
import bpy
import mathutils

from . import cli, convert

UNITS = ["BOX", "WEDGE", "CYLINDER", "HALF_CYLINDER", "QUARTER_CYLINDER", "CONE", "SPHERE", "PILL_RING"]


def unit_mesh(unit, param):
    name = f"mech.{unit}.{param:g}"
    mesh = bpy.data.meshes.get(name)
    if mesh is None:
        data = cli.run(["unit", unit, repr(float(param)), "raw"])
        mesh = bpy.data.meshes.new(name)
        indices = data["indices"]
        turned = [convert.SEAT_TURN @ mathutils.Vector(v) for v in data["vertices"]]
        mesh["lift"] = -min(v.z for v in turned)
        mesh.from_pydata([(v.x, v.y, v.z + mesh["lift"]) for v in turned], [], [tuple(indices[i:i + 3]) for i in range(0, len(indices), 3)])
        mesh.update()
        mesh.use_fake_user = True
    return mesh


def seat(unit, param):
    """The matrix taking the engine's mesh of `unit` to the mesh Blender holds."""
    return convert.seat(unit_mesh(unit, param)["lift"])
