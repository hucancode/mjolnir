"""Author mjolnir mechs in Blender: parts built of the engine's unit blocks, its joints, the assembly and hand-keyed clips, exported as a .mech file."""
import bpy
from bpy.props import StringProperty

from . import model, ui


class Preferences(bpy.types.AddonPreferences):
    bl_idname = __package__

    cli_path: StringProperty(name="mech command line", description="The engine's mech tool (make mech-tool)", subtype="FILE_PATH")

    def draw(self, context):
        self.layout.prop(self, "cli_path")


def register():
    bpy.utils.register_class(Preferences)
    model.register()
    ui.register()


def unregister():
    ui.unregister()
    model.unregister()
    bpy.utils.unregister_class(Preferences)
