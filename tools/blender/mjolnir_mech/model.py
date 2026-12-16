"""What a mech design is in a Blender scene.

A part is a collection under `Parts`: its shapes are mesh objects, its slots empties, its joints a list on the collection.
The assembly, the gait and the stance are on the scene. Nothing here is cached from the engine: Build asks it.
"""
import json

import bpy
from bpy.props import (BoolProperty, BoolVectorProperty, CollectionProperty, EnumProperty, FloatProperty, FloatVectorProperty, IntProperty,
                       PointerProperty, StringProperty)

from . import units

KINDS = ["HINGE", "PIN", "CARDAN", "BALL", "PIVOT", "SLIDE", "DISC"]
SYMMETRY = ["NONE", "X", "Y", "Z"]
PATTERNS = ["ALTERNATE", "WAVE", "WALK"]
DEFAULT_GAIT = {
    "pattern": "ALTERNATE",
    "gait": {"stride": 1.0, "swing": 0.4, "height": 0.4, "shrug": 0.5, "lean": 1.0, "foot": 0.5, "toe": 0.5, "period": [0.4, 1.0]},
}


def _items(names):
    return [(n, n.replace("_", " ").title(), "") for n in names]


def refresh_shape(self, context):
    self.id_data.data = units.shape_mesh(self.unit, self.param)
    refresh_mirror(self, context)


def refresh_mirror(self, context):
    obj = self.id_data
    for m in [m for m in obj.modifiers if m.name == "Mech mirror"]:
        obj.modifiers.remove(m)
    from . import convert
    axis = convert.MIRROR_AXIS[self.mirror]
    if axis is not None:
        m = obj.modifiers.new("Mech mirror", "MIRROR")
        m.use_axis = [i == axis for i in range(3)]


class JointItem(bpy.types.PropertyGroup):
    name: StringProperty(name="Name", default="joint")
    kind: EnumProperty(name="Kind", items=_items(KINDS), default="HINGE")
    bare: BoolProperty(name="Bare", description="No hardware, only the motion", default=False)
    twist: FloatProperty(name="Twist", subtype="ANGLE")
    extend: FloatProperty(name="Extend", description="How many tang lengths longer a disc's female lugs are")
    size: FloatProperty(name="Size", description="A scale on the hardware's fit to the parts it joins", default=1.0, min=0.01)
    min: FloatVectorProperty(name="Min", size=3)
    max: FloatVectorProperty(name="Max", size=3)
    flip: BoolVectorProperty(name="Flip", description="Axes that turn the other way for a positive value", size=3)


class PartProps(bpy.types.PropertyGroup):
    length: FloatProperty(name="Length", description="How far the part reaches below its joints", min=0.0)
    joints: CollectionProperty(type=JointItem)
    joint_index: IntProperty()
    preview_girth: FloatProperty(name="Girth", description="Width of the parts the preview joints join", default=1.0, min=0.01)


class ShapeProps(bpy.types.PropertyGroup):
    unit: EnumProperty(name="Unit", items=_items(units.UNITS), default="BOX", update=refresh_shape)
    param: FloatProperty(name="Param", description="A wedge's or arc's taper, a cone's top radius, a pill ring's reach", min=0.0, max=1.0, update=refresh_shape)
    stretch: BoolProperty(name="Stretch", description="Grows with the part's length")
    glow: BoolProperty(name="Glow")
    mirror: EnumProperty(name="Mirror", items=_items(SYMMETRY), default="NONE", update=refresh_mirror)


class SlotProps(bpy.types.PropertyGroup):
    name: StringProperty(name="Name", default="slot")
    mirror: EnumProperty(name="Mirror", items=_items(SYMMETRY), default="NONE")
    count: IntProperty(name="Count", min=0)
    step: FloatVectorProperty(name="Step", size=3, subtype="TRANSLATION")


class InstanceItem(bpy.types.PropertyGroup):
    name: StringProperty(name="Name", default="part")
    part: StringProperty(name="Part")
    parent: StringProperty(name="Parent")
    slot: StringProperty(name="Slot")
    twist: FloatProperty(name="Twist", subtype="ANGLE")
    repeat: IntProperty(name="Repeat", min=0)
    taper: FloatProperty(name="Taper", min=0.0)
    leg: BoolProperty(name="Leg")


CLASSES = [JointItem, PartProps, ShapeProps, SlotProps, InstanceItem]


def register():
    for c in CLASSES:
        bpy.utils.register_class(c)
    bpy.types.Collection.mjolnir_part = PointerProperty(type=PartProps)
    bpy.types.Object.mjolnir_shape = PointerProperty(type=ShapeProps)
    bpy.types.Object.mjolnir_slot = PointerProperty(type=SlotProps)
    bpy.types.Scene.mjolnir_assembly = CollectionProperty(type=InstanceItem)
    bpy.types.Scene.mjolnir_assembly_index = IntProperty()
    bpy.types.Scene.mjolnir_gait = StringProperty(default=json.dumps(DEFAULT_GAIT))
    bpy.types.Scene.mjolnir_pose = StringProperty(default="[]")
    bpy.types.Scene.mjolnir_built = StringProperty(default="")
    bpy.types.Action.mjolnir_export = BoolProperty(name="Export as clip", default=True)


def unregister():
    for attr, owner in [("mjolnir_part", bpy.types.Collection), ("mjolnir_shape", bpy.types.Object), ("mjolnir_slot", bpy.types.Object),
                        ("mjolnir_assembly", bpy.types.Scene), ("mjolnir_assembly_index", bpy.types.Scene), ("mjolnir_gait", bpy.types.Scene),
                        ("mjolnir_pose", bpy.types.Scene), ("mjolnir_built", bpy.types.Scene), ("mjolnir_export", bpy.types.Action)]:
        delattr(owner, attr)
    for c in reversed(CLASSES):
        bpy.utils.unregister_class(c)
