"""Author mjolnir mechs in Blender: a .mech file of pieces is an object tree (the mech's parts as objects, their freedom
the objects' locks and limits), read and written object for object."""
from . import pieces, ui


def register():
    pieces.register()
    ui.register()


def unregister():
    ui.unregister()
    pieces.unregister()
