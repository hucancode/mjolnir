"""The unit meshes shapes are made of, as the engine makes them."""
import bpy

from . import cli, convert

UNITS = ["BOX", "WEDGE", "CYLINDER", "HALF_CYLINDER", "QUARTER_CYLINDER", "CONE", "SPHERE", "PILL_RING"]


def _mesh(name, vertices, indices):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vertices, [], [tuple(indices[i:i + 3]) for i in range(0, len(indices), 3)])
    mesh.update()
    mesh.use_fake_user = True
    return mesh


def shape_mesh(unit, param):
    """The mesh of a shape: sized so the shape's scale is its size, in Blender's axes."""
    name = f"mech.{unit}.{param:g}"
    mesh = bpy.data.meshes.get(name)
    if mesh is None:
        data = cli.run(["unit", unit, repr(float(param))])
        mesh = _mesh(name, [convert.to_blender(v) for v in data["vertices"]], data["indices"])
    return mesh


def piece_mesh(unit, param, mesh=None):
    """The mesh of a piece: the engine's own coordinates, placed by a matrix that carries them to Blender. `mesh` is its
    vertices and indices when the engine has already said."""
    name = f"mech.piece.{unit}.{param:g}"
    found = bpy.data.meshes.get(name)
    if found is None:
        mesh = mesh or cli.run(["unit", unit, repr(float(param)), "raw"])
        found = _mesh(name, [tuple(v) for v in mesh["vertices"]], mesh["indices"])
    return found
