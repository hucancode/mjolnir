"""The Mech tab of the 3D view: author parts, joints and the assembly, build the mech, pose it, key it, export it."""
import json
import os

import bpy
from bpy.props import EnumProperty, StringProperty
from bpy_extras.io_utils import ExportHelper, ImportHelper

from . import anim, build as building, cli, convert, io_mech, model as design, units


def active_part(context):
    layer = context.view_layer.active_layer_collection.collection
    return layer if layer in list(io_mech.parts_collection(context.scene).children) else None


def presets_path():
    return os.path.join(bpy.utils.user_resource("CONFIG"), "mjolnir_mech_joints.json")


def presets():
    try:
        with open(presets_path()) as f:
            return json.load(f)
    except OSError:
        return {}


def _layer_collection(layer, collection):
    if layer.collection == collection:
        return layer
    for child in layer.children:
        found = _layer_collection(child, collection)
        if found:
            return found
    return None


class MECH_OT_new(bpy.types.Operator):
    bl_idname = "mech.new"
    bl_label = "New Mech"
    bl_description = "Set the scene up to author a mech"

    def execute(self, context):
        io_mech.clear(context.scene)
        io_mech.parts_collection(context.scene)
        context.scene.mjolnir_gait = json.dumps(design.DEFAULT_GAIT)
        context.scene.mjolnir_pose = "[]"
        return {"FINISHED"}


class MECH_OT_part_add(bpy.types.Operator):
    bl_idname = "mech.part_add"
    bl_label = "Add Part"
    name: StringProperty(name="Name", default="part")

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self)

    def execute(self, context):
        coll = bpy.data.collections.new(self.name)
        io_mech.parts_collection(context.scene).children.link(coll)
        context.view_layer.active_layer_collection = _layer_collection(context.view_layer.layer_collection, coll)
        return {"FINISHED"}


class MECH_OT_part_select(bpy.types.Operator):
    bl_idname = "mech.part_select"
    bl_label = "Edit Part"
    bl_description = "Show only this part"
    name: StringProperty()

    def execute(self, context):
        root = io_mech.parts_collection(context.scene)
        for c in root.children:
            _layer_collection(context.view_layer.layer_collection, c).hide_viewport = c.name != self.name
        context.view_layer.active_layer_collection = _layer_collection(context.view_layer.layer_collection, root.children[self.name])
        return {"FINISHED"}


class MECH_OT_shape_add(bpy.types.Operator):
    bl_idname = "mech.shape_add"
    bl_label = "Add Shape"
    unit: EnumProperty(name="Unit", items=design._items(units.UNITS))

    @classmethod
    def poll(cls, context):
        return active_part(context) is not None

    def execute(self, context):
        part = active_part(context)
        o = bpy.data.objects.new(f"{part.name}.shape", units.shape_mesh(self.unit, 0.0))
        part.objects.link(o)
        o.rotation_mode = convert.SHAPE_EULER_ORDER
        o.location = context.scene.cursor.location
        o.mjolnir_shape.unit = self.unit
        return {"FINISHED"}


class MECH_OT_slot_add(bpy.types.Operator):
    bl_idname = "mech.slot_add"
    bl_label = "Add Slot"
    bl_description = "A place on the part where another part bolts on: +Z is the way it leaves, +X its forward"

    @classmethod
    def poll(cls, context):
        return active_part(context) is not None

    def execute(self, context):
        part = active_part(context)
        o = bpy.data.objects.new(f"{part.name}.slot", None)
        o.empty_display_type = "SINGLE_ARROW"
        part.objects.link(o)
        o.location = context.scene.cursor.location
        return {"FINISHED"}


class MECH_OT_joint_add(bpy.types.Operator):
    bl_idname = "mech.joint_add"
    bl_label = "Add Joint"
    kind: EnumProperty(name="Kind", items=design._items(design.KINDS), default="HINGE")
    preset: StringProperty()

    @classmethod
    def poll(cls, context):
        return active_part(context) is not None

    def execute(self, context):
        props = active_part(context).mjolnir_part
        item = props.joints.add()
        if self.preset:
            for key, value in presets()[self.preset].items():
                setattr(item, key, value)
            item.name = self.preset
        else:
            item.kind = self.kind
            item.name = self.kind.lower()
        props.joint_index = len(props.joints) - 1
        return {"FINISHED"}


class MECH_OT_joint_remove(bpy.types.Operator):
    bl_idname = "mech.joint_remove"
    bl_label = "Remove Joint"

    @classmethod
    def poll(cls, context):
        part = active_part(context)
        return part is not None and len(part.mjolnir_part.joints) > 0

    def execute(self, context):
        props = active_part(context).mjolnir_part
        props.joints.remove(props.joint_index)
        props.joint_index = max(0, props.joint_index - 1)
        return {"FINISHED"}


class MECH_OT_joint_preset_save(bpy.types.Operator):
    bl_idname = "mech.joint_preset_save"
    bl_label = "Save Joint Preset"
    bl_description = "Keep the selected joint's kind and parameters under its name, to add to any part or mech"

    @classmethod
    def poll(cls, context):
        part = active_part(context)
        return part is not None and len(part.mjolnir_part.joints) > 0

    def execute(self, context):
        props = active_part(context).mjolnir_part
        j = io_mech._joint(props.joints[props.joint_index])
        name = j.pop("name")
        saved = presets()
        saved[name] = j
        os.makedirs(os.path.dirname(presets_path()), exist_ok=True)
        with open(presets_path(), "w") as f:
            json.dump(convert.clean(saved), f, indent=1)
        return {"FINISHED"}


class MECH_OT_joint_preview(bpy.types.Operator):
    bl_idname = "mech.joint_preview"
    bl_label = "Preview Hardware"
    bl_description = "Show the hardware the engine builds for this part's joints, at the part's girth"

    @classmethod
    def poll(cls, context):
        return active_part(context) is not None

    def execute(self, context):
        part = active_part(context)
        query = convert.clean({"joints": [io_mech._joint(j) for j in part.mjolnir_part.joints], "girth": part.mjolnir_part.preview_girth})
        pieces = cli.run(["joint"], stdin=json.dumps(query))
        coll = bpy.data.collections.get("Preview")
        if coll is None:
            coll = bpy.data.collections.new("Preview")
            context.scene.collection.children.link(coll)
        for o in list(coll.objects):
            bpy.data.objects.remove(o)
        for i, p in enumerate(pieces):
            o = bpy.data.objects.new(f"hardware{i:03d}", units.piece_mesh(p["unit"], 0.0))
            coll.objects.link(o)
            o.matrix_basis = building.C4 @ building.matrix(p["place"])
            o.hide_select = True
        return {"FINISHED"}


class MECH_OT_instance_add(bpy.types.Operator):
    bl_idname = "mech.instance_add"
    bl_label = "Add Instance"

    def execute(self, context):
        scene = context.scene
        item = scene.mjolnir_assembly.add()
        item.name = f"part{len(scene.mjolnir_assembly)}"
        scene.mjolnir_assembly_index = len(scene.mjolnir_assembly) - 1
        return {"FINISHED"}


class MECH_OT_instance_remove(bpy.types.Operator):
    bl_idname = "mech.instance_remove"
    bl_label = "Remove Instance"

    @classmethod
    def poll(cls, context):
        return len(context.scene.mjolnir_assembly) > 0

    def execute(self, context):
        scene = context.scene
        scene.mjolnir_assembly.remove(scene.mjolnir_assembly_index)
        scene.mjolnir_assembly_index = max(0, scene.mjolnir_assembly_index - 1)
        return {"FINISHED"}


class MECH_OT_build(bpy.types.Operator):
    bl_idname = "mech.build"
    bl_label = "Build"
    bl_description = "Build the mech as the engine does, ready to pose and key"

    def execute(self, context):
        try:
            building.build(context)
        except RuntimeError as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_stance_set(bpy.types.Operator):
    bl_idname = "mech.stance_set"
    bl_label = "Set Stance"
    bl_description = "Make the armature as it is posed now the pose the mech holds where no clip moves it"

    @classmethod
    def poll(cls, context):
        return building.armature(context.scene) is not None and bool(context.scene.mjolnir_built)

    def execute(self, context):
        scene = context.scene
        scene.mjolnir_pose = json.dumps(convert.clean(building.stance_read(building.armature(scene), json.loads(scene.mjolnir_built))))
        return {"FINISHED"}


class MECH_OT_export(bpy.types.Operator, ExportHelper):
    bl_idname = "mech.export"
    bl_label = "Export .mech"
    filename_ext = ".mech"
    filter_glob: StringProperty(default="*.mech", options={"HIDDEN"})

    def execute(self, context):
        try:
            built = json.loads(context.scene.mjolnir_built) if context.scene.mjolnir_built else None
            io_mech.write(context.scene, self.filepath, built)
        except anim.ExportError as e:
            self.report({"ERROR"}, "Cannot export without losing animation:\n" + str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_import(bpy.types.Operator, ImportHelper):
    bl_idname = "mech.import"
    bl_label = "Import .mech"
    filename_ext = ".mech"
    filter_glob: StringProperty(default="*.mech", options={"HIDDEN"})

    def execute(self, context):
        io_mech.read(context.scene, self.filepath)
        return {"FINISHED"}


class MECH_MT_joint_add(bpy.types.Menu):
    bl_idname = "MECH_MT_joint_add"
    bl_label = "Add Joint"

    def draw(self, context):
        for kind in design.KINDS:
            self.layout.operator("mech.joint_add", text=kind.title()).kind = kind
        self.layout.separator()
        for name in presets():
            self.layout.operator("mech.joint_add", text=name, icon="PRESET").preset = name


class MECH_MT_shape_add(bpy.types.Menu):
    bl_idname = "MECH_MT_shape_add"
    bl_label = "Add Shape"

    def draw(self, context):
        for unit in units.UNITS:
            self.layout.operator("mech.shape_add", text=unit.replace("_", " ").title()).unit = unit


class MECH_UL_joints(bpy.types.UIList):
    def draw_item(self, context, layout, data, item, icon, active_data, active_propname, index):
        layout.prop(item, "name", text="", emboss=False)
        layout.label(text=item.kind.title())


class MECH_UL_instances(bpy.types.UIList):
    def draw_item(self, context, layout, data, item, icon, active_data, active_propname, index):
        layout.prop(item, "name", text="", emboss=False)
        layout.label(text=item.part)


class _Panel:
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Mech"


class MECH_PT_mech(_Panel, bpy.types.Panel):
    bl_label = "Mech"

    def draw(self, context):
        col = self.layout.column(align=True)
        col.operator("mech.new")
        row = col.row(align=True)
        row.operator("mech.import", icon="IMPORT")
        row.operator("mech.export", icon="EXPORT")
        col.operator("mech.build", icon="ARMATURE_DATA")
        col.operator("mech.stance_set", icon="POSE_HLT")


class MECH_PT_parts(_Panel, bpy.types.Panel):
    bl_label = "Parts"

    def draw(self, context):
        layout = self.layout
        for c in io_mech.parts_collection(context.scene).children:
            layout.operator("mech.part_select", text=c.name, depress=c == active_part(context)).name = c.name
        layout.operator("mech.part_add", icon="ADD")
        part = active_part(context)
        if part is None:
            return
        props = part.mjolnir_part
        layout.prop(props, "length")
        row = layout.row(align=True)
        row.menu("MECH_MT_shape_add", icon="MESH_CUBE")
        row.operator("mech.slot_add", icon="EMPTY_SINGLE_ARROW")
        layout.label(text="Joints")
        row = layout.row()
        row.template_list("MECH_UL_joints", "", props, "joints", props, "joint_index", rows=3)
        col = row.column(align=True)
        col.menu("MECH_MT_joint_add", icon="ADD", text="")
        col.operator("mech.joint_remove", icon="REMOVE", text="")
        if 0 <= props.joint_index < len(props.joints):
            j = props.joints[props.joint_index]
            box = layout.box()
            for key in ("name", "kind", "bare", "size", "twist", "extend", "min", "max", "flip"):
                box.prop(j, key)
            box.operator("mech.joint_preset_save", icon="PRESET")
        layout.prop(props, "preview_girth")
        layout.operator("mech.joint_preview", icon="HIDE_OFF")


class MECH_PT_object(_Panel, bpy.types.Panel):
    bl_label = "Shape / Slot"

    @classmethod
    def poll(cls, context):
        return context.object is not None and context.object.type in {"MESH", "EMPTY"}

    def draw(self, context):
        o = context.object
        for key in (("unit", "param", "stretch", "glow", "mirror") if o.type == "MESH" else ("name", "mirror", "count", "step")):
            self.layout.prop(o.mjolnir_shape if o.type == "MESH" else o.mjolnir_slot, key)


class MECH_PT_assembly(_Panel, bpy.types.Panel):
    bl_label = "Assembly"

    def draw(self, context):
        scene = context.scene
        layout = self.layout
        row = layout.row()
        row.template_list("MECH_UL_instances", "", scene, "mjolnir_assembly", scene, "mjolnir_assembly_index", rows=4)
        col = row.column(align=True)
        col.operator("mech.instance_add", icon="ADD", text="")
        col.operator("mech.instance_remove", icon="REMOVE", text="")
        if 0 <= scene.mjolnir_assembly_index < len(scene.mjolnir_assembly):
            i = scene.mjolnir_assembly[scene.mjolnir_assembly_index]
            layout.prop_search(i, "part", bpy.data, "collections")
            layout.prop_search(i, "parent", scene, "mjolnir_assembly")
            holder = bpy.data.collections.get(next((p.part for p in scene.mjolnir_assembly if p.name == i.parent), ""))
            if holder:
                layout.prop_search(i, "slot", holder, "objects")
            for key in ("twist", "repeat", "taper", "leg"):
                layout.prop(i, key)


class MECH_PT_clips(_Panel, bpy.types.Panel):
    bl_label = "Clips"

    def draw(self, context):
        for a in bpy.data.actions:
            self.layout.prop(a, "mjolnir_export", text=a.name)


CLASSES = [
    MECH_OT_new, MECH_OT_part_add, MECH_OT_part_select, MECH_OT_shape_add, MECH_OT_slot_add, MECH_OT_joint_add,
    MECH_OT_joint_remove, MECH_OT_joint_preset_save, MECH_OT_joint_preview, MECH_OT_instance_add, MECH_OT_instance_remove,
    MECH_OT_build, MECH_OT_stance_set, MECH_OT_export, MECH_OT_import, MECH_MT_joint_add, MECH_MT_shape_add, MECH_UL_joints,
    MECH_UL_instances, MECH_PT_mech, MECH_PT_parts, MECH_PT_object, MECH_PT_assembly, MECH_PT_clips,
]


def register():
    for c in CLASSES:
        bpy.utils.register_class(c)


def unregister():
    for c in reversed(CLASSES):
        bpy.utils.unregister_class(c)
