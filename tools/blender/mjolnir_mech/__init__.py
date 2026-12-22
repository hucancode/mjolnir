"""Author mjolnir mechs in Blender: a .mech file of pieces is an armature (a piece a bone, its look the mesh on the bone, its freedom
the bone's locks and limits, its controls the bone's constraints), read and written bone for bone."""
from . import pieces, ui


def register():
    pieces.register()
    ui.register()


def unregister():
    ui.unregister()
    pieces.unregister()
