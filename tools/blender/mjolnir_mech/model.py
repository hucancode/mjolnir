"""What a mech rig is in a Blender scene, beyond Blender's own armature, objects, drivers and actions.

A node is a mesh object parented to its bone, its unit, param and glow kept on it. A channel's base, the value it holds
where no clip moves it, is kept on its pose bone. An action is a clip unless it is marked not to be exported.
"""
import bpy
from bpy.props import BoolProperty, EnumProperty, FloatProperty, FloatVectorProperty, PointerProperty

from . import units


def refresh_node(self, context):
    self.id_data.data = units.unit_mesh(self.unit, self.param)


class NodeProps(bpy.types.PropertyGroup):
    unit: EnumProperty(name="Unit", items=[(u, u.replace("_", " ").title(), "") for u in units.UNITS], default="BOX", update=refresh_node)
    param: FloatProperty(name="Param", description="A wedge's or arc's taper, a cone's top radius, a pill ring's reach", min=0.0, max=1.0, update=refresh_node)
    glow: FloatProperty(name="Glow", description="0 none, 1 its colour lit", min=0.0, max=1.0)


def register():
    bpy.utils.register_class(NodeProps)
    bpy.types.Object.mjolnir_node = PointerProperty(type=NodeProps)
    bpy.types.PoseBone.mjolnir_base = FloatVectorProperty(name="Base", description="Turns x, y, z then slides x, y, z where no clip moves the bone", size=6)
    bpy.types.Action.mjolnir_export = BoolProperty(name="Export as clip", default=True)


def unregister():
    del bpy.types.Action.mjolnir_export
    del bpy.types.PoseBone.mjolnir_base
    del bpy.types.Object.mjolnir_node
    bpy.utils.unregister_class(NodeProps)
