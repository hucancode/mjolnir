"""The Mech tab of the 3D view: import and export rigs, add nodes, joints and couplings at a bone, make parts of the
mech's limbs and bolt parts onto it, check the hardware against the channels, set the base pose, and choose the clips."""
import os
import tempfile

import bpy
import mathutils
from bpy.props import EnumProperty, FloatProperty, FloatVectorProperty, StringProperty
from bpy_extras.io_utils import ExportHelper, ImportHelper

from . import anim, cli, convert, hardware, parts, prefab, rig_io, units

PLANS = os.path.join(os.path.dirname(__file__), "plans")
PLAN_ITEMS = [(n[:-5], n[:-5].title(), "") for n in sorted(os.listdir(PLANS)) if n.endswith(".mech")]
FAILED = (anim.ExportError, rig_io.RigError, parts.PartError, ValueError, RuntimeError)


def active_bone(context):
    arm = rig_io.armature(context.scene)
    return arm, (arm.data.bones.active if arm else None)


def cursor_socket(context, arm, bone):
    """The 3D cursor as a socket in `bone`'s frame: +Z the way a part leaves it, +X its forward."""
    m = prefab.bone_frame(arm, bone, context.scene.cursor.matrix)
    return {"position": list(m.translation), "normal": list(m.col[2].xyz.normalized()), "forward": list(m.col[0].xyz.normalized())}


def rebuild(op, context, change):
    """Write the rig, let `change(rig, arm)` change it, read it back: Blender's state goes through the file's blocks."""
    try:
        rig = rig_io.write(context)
        change(rig, rig_io.armature(context.scene))
        rig_io.read(context, rig)
    except FAILED as e:
        op.report({"ERROR"}, str(e))
        return {"CANCELLED"}
    return {"FINISHED"}


def check(context):
    """`mech check` of the scene's rig: where its nodes fail its channels."""
    path = os.path.join(tempfile.mkdtemp(prefix="mech"), "rig.mech")
    rig_io.save(context, path)
    return cli.run(["check", path], allow_failure=True)["problems"] or []


class MECH_OT_import(bpy.types.Operator, ImportHelper):
    bl_idname = "mech.import"
    bl_label = "Import .mech"
    filename_ext = ".mech"
    filter_glob: StringProperty(default="*.mech", options={"HIDDEN"})

    def execute(self, context):
        rig_io.load(context, self.filepath)
        return {"FINISHED"}


class MECH_OT_export(bpy.types.Operator, ExportHelper):
    bl_idname = "mech.export"
    bl_label = "Export .mech"
    filename_ext = ".mech"
    filter_glob: StringProperty(default="*.mech", options={"HIDDEN"})

    def execute(self, context):
        try:
            rig_io.save(context, self.filepath)
        except FAILED as e:
            self.report({"ERROR"}, "Cannot export without losing what the engine plays:\n" + str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_plan_new(bpy.types.Operator):
    bl_idname = "mech.plan_new"
    bl_label = "New From Plan"
    bl_description = "Start from a body plan: bones, nodes, channels and drivers, ready to reshape"
    bl_options = {"UNDO"}

    plan: EnumProperty(name="Plan", items=PLAN_ITEMS)

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self)

    def execute(self, context):
        rig_io.load(context, os.path.join(PLANS, f"{self.plan}.mech"))
        return {"FINISHED"}


class MECH_OT_check(bpy.types.Operator):
    bl_idname = "mech.check"
    bl_label = "Check"
    bl_description = "Ask the engine where the nodes fail the channels: a joint not shown, nodes floating, a stop that drives a part into another"

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        try:
            problems = check(context)
        except FAILED as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        arm = rig_io.armature(context.scene)
        placed = rig_io.nodes(arm)
        for o in placed:
            o.select_set(False)
        for p in problems:
            named = [placed[n].name for n in p["nodes"] if 0 <= n < len(placed)]
            for n in named:
                bpy.data.objects[n].select_set(True)
            if p["fault"] == "BLOCKED":
                prop, index = convert.axis_path(p["axis"])
                getattr(arm.pose.bones[p["bone"]], prop)[index] = p["value"]
            self.report({"WARNING"}, f"{p['fault'].lower()}: {p['bone']} {p['axis']} {p['value']:.3f} {' '.join(named)}")
        if not problems:
            self.report({"INFO"}, "the nodes show every channel, hang together and clear every stop")
        return {"FINISHED"}


class MECH_OT_base_set(bpy.types.Operator):
    bl_idname = "mech.base_set"
    bl_label = "Set Base"
    bl_description = "Make the pose as it is now the pose the mech holds where no clip moves it"
    bl_options = {"UNDO"}

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        for b in rig_io.armature(context.scene).pose.bones:
            b.mjolnir_base = list(b.rotation_euler) + list(b.location)
        return {"FINISHED"}


class MECH_OT_base_show(bpy.types.Operator):
    bl_idname = "mech.base_show"
    bl_label = "Show Base"
    bl_description = "Pose the mech as it stands where no clip moves it"
    bl_options = {"UNDO"}

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        arm = rig_io.armature(context.scene)
        if arm.animation_data:
            arm.animation_data.action = None
        rig_io.show_base(arm)
        return {"FINISHED"}


class _AtBone:
    bl_options = {"UNDO"}

    @classmethod
    def poll(cls, context):
        return active_bone(context)[1] is not None


class MECH_OT_node_add(_AtBone, bpy.types.Operator):
    bl_idname = "mech.node_add"
    bl_label = "Add Node"
    bl_description = "A unit mesh riding the active bone, at the 3D cursor"
    unit: EnumProperty(name="Unit", items=[(u, u.replace("_", " ").title(), "") for u in units.UNITS])

    def execute(self, context):
        arm, bone = active_bone(context)
        o = bpy.data.objects.new(f"node{len(rig_io.nodes(arm)):04d}", units.unit_mesh(self.unit, 0.0))
        rig_io.collection(context.scene).objects.link(o)
        o.parent, o.parent_type, o.parent_bone = arm, "BONE", bone.name
        o.matrix_world = context.scene.cursor.matrix
        o.mjolnir_node.unit = self.unit
        for other in context.selected_objects:
            other.select_set(False)
        o.select_set(True)
        context.view_layer.objects.active = o
        bpy.ops.transform.translate("INVOKE_DEFAULT")
        return {"FINISHED"}


class MECH_OT_joint_add(_AtBone, bpy.types.Operator):
    bl_idname = "mech.joint_add"
    bl_label = "Add Joint"
    bl_description = "A joint on the active bone at the 3D cursor, as the engine's rules make it: its bones, channels and hardware"

    name: StringProperty(name="Name", default="joint")
    kind: EnumProperty(name="Kind", items=[(k, k.title(), "") for k in hardware.KINDS], default="HINGE")
    lo: FloatVectorProperty(name="Min", size=3, default=(-1, -1, -1))
    hi: FloatVectorProperty(name="Max", size=3, default=(1, 1, 1))
    size: FloatProperty(name="Size", description="How big the hardware is: 1 is a hinge 1.6 wide, 0 none", min=0.0, default=0.5)
    extend: FloatProperty(name="Extend", description="A disc's female lugs, tang lengths longer than its male tang", min=0.0)

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self)

    def draw(self, context):
        layout = self.layout
        for key in ("name", "kind", "size"):
            layout.prop(self, key)
        for k, label in enumerate(hardware.STOP_LABELS[self.kind]):
            row = layout.row(align=True)
            row.label(text=label)
            row.prop(self, "lo", index=k, text="")
            row.prop(self, "hi", index=k, text="")
        if self.kind == "DISC":
            layout.prop(self, "extend")

    def execute(self, context):
        arm, bone = active_bone(context)
        at = bone.name
        made, problems = hardware.joint(self.name, self.kind, self.lo, self.hi, self.size, self.extend, cursor_socket(context, arm, at))

        def change(rig, arm):
            prefab.merge(rig, made, [b["name"] for b in rig["bones"]].index(at), mathutils.Matrix.Identity(4), lambda n: n)

        for p in problems:
            self.report({"WARNING"}, f"{p['fault'].lower()}: {p['bone']} {p['axis']} at {p['value']:.3f}")
        return rebuild(self, context, change)


class MECH_OT_part_make(_AtBone, bpy.types.Operator):
    bl_idname = "mech.part_make"
    bl_label = "Make Part"
    bl_description = "Copy the active bone, the bones under it and their nodes into a part of its own, an asset standing in the bone's plug frame"
    bl_options = {"UNDO"}

    name: StringProperty(name="Name", default="part")

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self)

    def execute(self, context):
        arm, bone = active_bone(context)
        part = parts.extract(context, arm, bone.name, self.name)
        part.users_collection[0].asset_mark()
        return {"FINISHED"}


class MECH_OT_bolt(bpy.types.Operator):
    bl_idname = "mech.bolt"
    bl_label = "Bolt"
    bl_description = "Bolt the selected parts onto the mech: each part's origin stands on a node, +Z out, and its first bone joins that node's bone"
    bl_options = {"UNDO"}

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        mech = rig_io.armature(context.scene)
        for part in [o for o in context.selected_objects if o.type == "ARMATURE" and o != mech]:
            try:
                parts.bolt(context, mech, part, part.name)
            except FAILED as e:
                self.report({"ERROR"}, str(e))
                return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_nodes_mirror(bpy.types.Operator):
    bl_idname = "mech.nodes_mirror"
    bl_label = "Mirror Nodes"
    bl_description = "After Armature > Symmetrize: give each bone that has no nodes its mirror bone's nodes, reflected across x"
    bl_options = {"UNDO"}

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        made = parts.mirror_nodes(context, rig_io.armature(context.scene))
        self.report({"INFO"}, f"{made} nodes mirrored")
        return {"FINISHED"}


class MECH_OT_snap(bpy.types.Operator):
    bl_idname = "mech.snap"
    bl_label = "Snap to Surfaces"
    bl_description = "Moving anything snaps it flush onto the surface under the mouse, turned to lie on it: a node's origin is its foot, +Z out"

    def execute(self, context):
        tools = context.scene.tool_settings
        tools.use_snap = not tools.use_snap
        tools.snap_elements = {"FACE_PROJECT"}
        tools.snap_target = "ACTIVE"
        tools.use_snap_align_rotation = True
        return {"FINISHED"}


class MECH_OT_coupling_add(_AtBone, bpy.types.Operator):
    bl_idname = "mech.coupling_add"
    bl_label = "Add Coupling"
    bl_description = "Two control bones that spread their turns over the selected bones' channel: one number keys the whole chain"

    name: StringProperty(name="Name", default="chain")
    axis: EnumProperty(name="Axis", items=[(a, a.replace("_", " ").title(), "") for a in convert.AXES], default="ROTATE_Z")
    weights: EnumProperty(name="Weights", items=[("RAMP", "Ramp", "Each bone turns more than the one before"), ("EQUAL", "Equal", "Every bone turns the same")])

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self)

    def execute(self, context):
        arm, _ = active_bone(context)
        names = [b.name for b in sorted((b for b in arm.data.bones if b.select), key=lambda b: len(b.parent_recursive))]

        def change(rig, arm):
            index = {b["name"]: i for i, b in enumerate(rig["bones"])}
            prefab.coupling(rig, [index[n] for n in names], self.axis, self.name, self.weights)

        return rebuild(self, context, change)


class MECH_OT_nodes_edit(_AtBone, bpy.types.Operator):
    bl_idname = "mech.nodes_edit"
    bl_label = "Edit Bone's Nodes"
    bl_description = "Only the active bone's nodes drawn solid and selectable, the rest ghosted behind them"

    def execute(self, context):
        arm, bone = active_bone(context)
        for o in rig_io.nodes(arm):
            own = o.parent_bone == bone.name
            o.hide_select, o.display_type = not own, "TEXTURED" if own else "WIRE"
        return {"FINISHED"}


class MECH_OT_nodes_all(bpy.types.Operator):
    bl_idname = "mech.nodes_all"
    bl_label = "Edit All Nodes"
    bl_options = {"UNDO"}

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        for o in rig_io.nodes(rig_io.armature(context.scene)):
            o.hide_select, o.display_type = False, "TEXTURED"
        return {"FINISHED"}


class MECH_OT_clip_play(bpy.types.Operator):
    bl_idname = "mech.clip_play"
    bl_label = "Play Clip"
    bl_options = {"UNDO"}
    clip: StringProperty()

    @classmethod
    def poll(cls, context):
        return rig_io.armature(context.scene) is not None

    def execute(self, context):
        action = bpy.data.actions[self.clip]
        anim.assign(rig_io.armature(context.scene), action)
        context.scene.frame_start, context.scene.frame_end = (int(f) for f in action.frame_range)
        return {"FINISHED"}


class MECH_MT_node_add(bpy.types.Menu):
    bl_idname = "MECH_MT_node_add"
    bl_label = "Add Node"

    def draw(self, context):
        for unit in units.UNITS:
            self.layout.operator("mech.node_add", text=unit.replace("_", " ").title()).unit = unit


class _Panel:
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Mech"


class MECH_PT_mech(_Panel, bpy.types.Panel):
    bl_label = "Mech"

    def draw(self, context):
        col = self.layout.column(align=True)
        col.operator("mech.plan_new")
        row = col.row(align=True)
        row.operator("mech.import", icon="IMPORT")
        row.operator("mech.export", icon="EXPORT")
        col.operator("mech.check", icon="CHECKMARK")
        col.operator("mech.snap", icon="SNAP_FACE", depress=context.scene.tool_settings.use_snap)
        col.operator("mech.bolt", icon="LINKED")
        col.operator("mech.nodes_mirror", icon="MOD_MIRROR")
        row = col.row(align=True)
        row.operator("mech.base_set", icon="POSE_HLT")
        row.operator("mech.base_show", icon="ARMATURE_DATA")


class MECH_PT_bone(_Panel, bpy.types.Panel):
    bl_label = "Bone"

    def draw(self, context):
        layout = self.layout
        arm, bone = active_bone(context)
        if bone is None:
            layout.label(text="Select a bone")
            return
        layout.label(text=bone.name, icon="BONE_DATA")
        layout.prop(arm.pose.bones[bone.name], "mjolnir_base")
        col = layout.column(align=True)
        col.menu("MECH_MT_node_add", icon="MESH_CUBE")
        col.operator("mech.joint_add", icon="CONSTRAINT_BONE")
        col.operator("mech.part_make", icon="OUTLINER_COLLECTION")
        col.operator("mech.coupling_add", icon="CON_TRANSLIKE")
        row = col.row(align=True)
        row.operator("mech.nodes_edit", icon="EDITMODE_HLT")
        row.operator("mech.nodes_all", icon="HIDE_OFF")


class MECH_PT_node(_Panel, bpy.types.Panel):
    bl_label = "Node"

    @classmethod
    def poll(cls, context):
        o = context.object
        return o is not None and o.type == "MESH" and o.parent_type == "BONE"

    def draw(self, context):
        for key in ("unit", "param", "glow"):
            self.layout.prop(context.object.mjolnir_node, key)


class MECH_PT_clips(_Panel, bpy.types.Panel):
    bl_label = "Clips"

    def draw(self, context):
        for a in bpy.data.actions:
            row = self.layout.row(align=True)
            row.prop(a, "mjolnir_export", text=a.name)
            row.operator("mech.clip_play", text="", icon="PLAY").clip = a.name


CLASSES = [
    MECH_OT_import, MECH_OT_export, MECH_OT_plan_new, MECH_OT_check, MECH_OT_base_set, MECH_OT_base_show, MECH_OT_node_add,
    MECH_OT_joint_add, MECH_OT_part_make, MECH_OT_bolt, MECH_OT_nodes_mirror, MECH_OT_snap, MECH_OT_coupling_add, MECH_OT_nodes_edit, MECH_OT_nodes_all, MECH_OT_clip_play,
    MECH_MT_node_add, MECH_PT_mech, MECH_PT_bone, MECH_PT_node, MECH_PT_clips,
]


def register():
    for c in CLASSES:
        bpy.utils.register_class(c)


def unregister():
    for c in reversed(CLASSES):
        bpy.utils.unregister_class(c)
