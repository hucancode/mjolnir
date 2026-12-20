"""The add-on's panels and operators: import and export a mech, show a clip, and a piece's look."""
import bpy
import gpu
import mathutils
from bpy.props import StringProperty
from bpy_extras.io_utils import ExportHelper, ImportHelper

from gpu_extras.batch import batch_for_shader

from . import anim, convert, hardware, pieces

FAILED = (pieces.RigError, anim.ExportError)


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


class MECH_PT_piece(_Panel, bpy.types.Panel):
    bl_label = "Piece"

    @classmethod
    def poll(cls, context):
        return context.object is not None

    def draw(self, context):
        o = context.object
        col = self.layout.column(align=True)
        col.prop(o, "mech_unit")
        col.prop(o, "mech_param")
        row = self.layout.row(align=True)
        row.prop(o.mech_mate, "base", text="B")
        row.prop(o.mech_mate, "padding", text="P")
        row.prop(o.mech_mate, "disc", text="Disc")
        row.prop(o.mech_mate, "hidden", text="Hide")


class MECH_PT_clips(_Panel, bpy.types.Panel):
    bl_label = "Clips"

    def draw(self, context):
        clips = sorted({a.name.rpartition(anim.SEPARATOR)[0] for a in bpy.data.actions if anim.SEPARATOR in a.name})
        for name in clips:
            self.layout.operator("mech.clip_play", text=name, icon="PLAY").clip = name


_handle = None


def edges(corners):
    return [(corners[a], corners[b]) for a in range(8) for b in range(a + 1, 8) if bin(a ^ b).count("1") == 1]


def draw_looks():
    """Each part's look box as wire, and the hardware of each joint as the engine will build it."""
    mine = pieces.objects(bpy.context.scene)
    parts = pieces.parts(mine)
    boxes, hardware_lines = [], []
    for o in mine:
        if o.name in parts.look:
            centre, size = parts.look[o.name]
            c, s = mathutils.Vector(convert.blender_vector(centre)), mathutils.Vector(convert.blender_vector(size)) * 0.5
            s = mathutils.Vector((abs(s[0]), abs(s[1]), abs(s[2])))
            boxes += edges([o.matrix_world @ (c + mathutils.Vector((x * s[0], y * s[1], z * s[2]))) for x in (-1, 1) for y in (-1, 1) for z in (-1, 1)])
        for box in hardware.boxes(o, mine, parts):
            hardware_lines += edges(box)
    wire(boxes, (0.2, 0.8, 1.0, 1.0))
    wire(hardware_lines, (1.0, 0.75, 0.2, 1.0))


def wire(lines, color):
    shader = gpu.shader.from_builtin("UNIFORM_COLOR")
    shader.uniform_float("color", color)
    gpu.state.line_width_set(1.0)
    batch_for_shader(shader, "LINES", {"pos": [p for line in lines for p in line]}).draw(shader)


CLASSES = [MECH_OT_import, MECH_OT_export, MECH_OT_clip_play, MECH_PT_mech, MECH_PT_piece, MECH_PT_clips]


def register():
    global _handle
    for c in CLASSES:
        bpy.utils.register_class(c)
    _handle = bpy.types.SpaceView3D.draw_handler_add(draw_looks, (), "WINDOW", "POST_VIEW")


def unregister():
    bpy.types.SpaceView3D.draw_handler_remove(_handle, "WINDOW")
    for c in reversed(CLASSES):
        bpy.utils.unregister_class(c)
