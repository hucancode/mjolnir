"""The add-on's panels and operators: import and export a mech, show a clip, a piece's look and mate, and duplicate or
mirror a part."""
import bpy
import gpu
import mathutils
from bpy.props import StringProperty
from bpy_extras.io_utils import ExportHelper, ImportHelper

from gpu_extras.batch import batch_for_shader

from . import anim, controls, convert, drivers, hardware, parts, pieces

FAILED = (pieces.RigError, anim.ExportError, controls.ControlError, drivers.DriverError)


class MECH_OT_import(bpy.types.Operator, ImportHelper):
    bl_idname = "mech.import"
    bl_label = "Import .mech"
    filename_ext = ".mech"
    filter_glob: StringProperty(default="*.mech", options={"HIDDEN"})

    def execute(self, context):
        try:
            pieces.load(context, self.filepath)
        except FAILED as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_export(bpy.types.Operator, ExportHelper):
    bl_idname = "mech.export"
    bl_label = "Export .mech"
    filename_ext = ".mech"
    filter_glob: StringProperty(default="*.mech", options={"HIDDEN"})

    def execute(self, context):
        try:
            pieces.save(context, self.filepath)
        except FAILED as e:
            self.report({"ERROR"}, "Cannot export without losing what the engine plays:\n" + str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_clip_play(bpy.types.Operator):
    bl_idname = "mech.clip_play"
    bl_label = "Show clip"
    clip: StringProperty()

    def execute(self, context):
        pieces.play(context, self.clip)
        return {"FINISHED"}


class _Panel:
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Mech"


class MECH_PT_mech(_Panel, bpy.types.Panel):
    bl_label = "Mech"

    def draw(self, context):
        row = self.layout.row(align=True)
        row.operator("mech.import", icon="IMPORT")
        row.operator("mech.export", icon="EXPORT")


class MECH_OT_duplicate(bpy.types.Operator):
    bl_idname = "mech.duplicate"
    bl_label = "Duplicate part"
    bl_description = "Copy the selected bones with the bones under them, their looks, stops and controls"
    mirror = False

    @classmethod
    def poll(cls, context):
        return pieces.armature(context.scene) is not None and context.mode == "POSE" and bool(context.selected_pose_bones)

    def execute(self, context):
        roots = [pb.name for pb in context.selected_pose_bones]
        bpy.ops.object.mode_set(mode="OBJECT")
        try:
            pieces.duplicate(context, roots, self.mirror)
        except FAILED as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        return {"FINISHED"}


class MECH_OT_mirror(MECH_OT_duplicate):
    bl_idname = "mech.mirror"
    bl_label = "Mirror part"
    bl_description = "Copy the selected bones with the bones under them across x, left for right"
    mirror = True


class MECH_PT_piece(_Panel, bpy.types.Panel):
    bl_label = "Piece"

    @classmethod
    def poll(cls, context):
        return context.active_bone is not None

    def draw(self, context):
        b = context.active_bone
        row = self.layout.row(align=True)
        row.prop(b.mech_mate, "size", expand=True)
        row.prop(b.mech_mate, "hidden", text="Hide")
        row = self.layout.row(align=True)
        row.operator("mech.duplicate", icon="DUPLICATE")
        row.operator("mech.mirror", icon="MOD_MIRROR")
        col = self.layout.column(align=True)
        col.prop(b, "mech_unit")
        col.prop(b, "mech_param")


class MECH_PT_clips(_Panel, bpy.types.Panel):
    bl_label = "Clips"

    def draw(self, context):
        for action in anim.clips():
            self.layout.operator("mech.clip_play", text=action.name, icon="PLAY").clip = action.name


_handle = None


CORNERS = [(x, y, z) for x in (-1, 1) for y in (-1, 1) for z in (-1, 1)]


def edges(corners):
    return [(corners[a], corners[b]) for a in range(8) for b in range(a + 1, 8) if bin(a ^ b).count("1") == 1]


def draw_looks():
    """Each part's look box as wire, and the hardware of each joint as the engine will build it."""
    arm = pieces.armature(bpy.context.scene)
    if arm is None:
        return
    ps = convert.full({"pieces": pieces.pieces_of(arm)})["pieces"]
    pr = parts.parts(ps)
    steered = hardware.steered(ps, convert.full({"controls": controls.write(arm, [p["name"] for p in ps])})["controls"])
    place = lambda name, local: arm.matrix_world @ arm.pose.bones[name].matrix @ local
    boxes, hardware_lines = [], []
    for i, p in enumerate(ps):
        if p["name"] in pr.look:
            centre, size = pr.look[p["name"]]
            boxes += edges([place(p["name"], mathutils.Vector([c + s * k * 0.5 for c, s, k in zip(centre, size, ks)])) for ks in CORNERS])
        for holder, corners in hardware.boxes(ps, pr, i, steered):
            hardware_lines += edges([place(holder, c) for c in corners])
    wire(boxes, (0.2, 0.8, 1.0, 1.0))
    wire(hardware_lines, (1.0, 0.75, 0.2, 1.0))


def wire(lines, color):
    shader = gpu.shader.from_builtin("UNIFORM_COLOR")
    shader.uniform_float("color", color)
    gpu.state.line_width_set(1.0)
    batch_for_shader(shader, "LINES", {"pos": [p for line in lines for p in line]}).draw(shader)


CLASSES = [MECH_OT_import, MECH_OT_export, MECH_OT_clip_play, MECH_OT_duplicate, MECH_OT_mirror, MECH_PT_mech, MECH_PT_piece, MECH_PT_clips]


def register():
    global _handle
    for c in CLASSES:
        bpy.utils.register_class(c)
    _handle = bpy.types.SpaceView3D.draw_handler_add(draw_looks, (), "WINDOW", "POST_VIEW")


def unregister():
    bpy.types.SpaceView3D.draw_handler_remove(_handle, "WINDOW")
    for c in reversed(CLASSES):
        bpy.utils.unregister_class(c)
