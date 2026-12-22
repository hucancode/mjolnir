"""Where the engine's numbers and Blender's differ, and nowhere else.

The engine is Y-up and Blender Z-up: a point there is C4 @ the point here. A bone's own axes are the engine piece's, so its
location and rotation_euler are the piece's slides and turns as they are, and its Y axis (the bone's length) is the
piece's y; only a bone in armature space, as the rest of the rig places it, differs by C4.
"""
import json
import struct
from decimal import Decimal

import mathutils

C4 = mathutils.Matrix(((1, 0, 0, 0), (0, 0, 1, 0), (0, -1, 0, 0), (0, 0, 0, 1)))
C4_INVERSE = C4.inverted()

AXES = ["ROTATE_X", "ROTATE_Y", "ROTATE_Z", "MOVE_X", "MOVE_Y", "MOVE_Z"]
# Blender's (property, index) of a bone's channel and the engine's axis it is
CHANNELS = {(prop, i): AXES[3 * k + i] for k, prop in enumerate(("rotation_euler", "location")) for i in range(3)}
BLENDER_CHANNEL = {axis: key for key, axis in CHANNELS.items()}


def engine_world(m):
    """The engine's placement of a bone placed `m` in armature space."""
    return C4 @ m


def blender_world(m):
    return C4_INVERSE @ m


# Blender holds f32 and every import and export adds a few ulps; a matrix kept to this many decimals is a value a
# round trip returns exactly (a hundredth of a millimetre on a metre-sized mech)
MATRIX_DECIMALS = 5


def flat(m):
    """The engine's matrix of m, column by column, at the decimals a round trip keeps exactly."""
    return [round(m[r][c], MATRIX_DECIMALS) + 0.0 for c in range(4) for r in range(4)]


def f32(x):
    return struct.unpack("f", struct.pack("f", x))[0]


def f32_repr(x):
    """The shortest decimal that is the same f32, so a file says what the engine reads and nothing more."""
    x = f32(x)
    for digits in range(1, 10):
        shorter = float(f"{x:.{digits}g}")
        if f32(shorter) == x:
            return shorter
    return x


def clean(value):
    """value with every float written as f32_repr, tuples and vectors as lists."""
    if isinstance(value, float):
        return f32_repr(value)
    if isinstance(value, dict):
        return {k: clean(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)) or hasattr(value, "__len__") and not isinstance(value, (str, bytes)):
        return [clean(v) for v in value]
    return value


# every field of the file and of each of its records at the engine's zero value, which a file leaves out and reads back as it is
RECORDS = {
    "": {"pieces": [], "drivers": [], "clips": [], "controls": []},
    "pieces": {"name": "", "parent": 0, "rest_at": [0.0] * 3, "rest_turn": [0.0] * 3, "order": "XYZ",
               "pose": [0.0] * 6, "free": 0, "lo": [0.0] * 6, "hi": [0.0] * 6, "stiff": [0.0] * 3, "unit": "BOX", "param": 0.0, "material": "",
               "centre": [0.0] * 3, "size": [0.0] * 3,
               "mate": {"size": "M", "hidden": False}, "detached": False},
    "mate": {"size": "M", "hidden": False},
    "drivers": {"piece": "", "axis": "ROTATE_X", "expression": "", "vars": []},
    "vars": {"name": "", "piece": "", "axis": "ROTATE_X"},
    "controls": {"kind": "IK", "piece": "", "target": "", "pole": "", "handles": [], "chain": 0, "tip": [0.0] * 3, "distance": 0.0, "weight": 0.0},
    "clips": {"name": "", "fps": 0.0, "fps_base": 0.0, "range": [0.0, 0.0], "curves": [], "keys": []},
    "curves": {"piece": "", "axis": "ROTATE_X", "first": 0, "count": 0, "extrapolation": "CONSTANT", "smoothing": "NONE",
               "before": "NONE", "after": "NONE", "before_cycles": 0, "after_cycles": 0},
    "keys": {"frame": 0.0, "value": 0.0, "left": [0.0, 0.0], "right": [0.0, 0.0], "interpolation": "BEZIER", "easing": "AUTO",
             "back": 0.0, "amplitude": 0.0, "period": 0.0, "handles": ["AUTO_CLAMPED", "AUTO_CLAMPED"], "kind": "KEYFRAME"},
}


def full(value, name=""):
    """A file as it reads, every field it leaves out filled with its zero."""
    if isinstance(value, dict):
        return {k: full(v, k) for k, v in {**RECORDS.get(name, {}), **value}.items()}
    if isinstance(value, list):
        return [full(v, name) for v in value]
    return value


def lean(value, name=""):
    """A file with every field at its zero left out, in the engine's field order."""
    if isinstance(value, dict):
        zero = RECORDS.get(name, {})
        order = list(zero) + [k for k in value if k not in zero]
        return {k: lean(value[k], k) for k in order if k in value and value[k] != zero.get(k, None)}
    if isinstance(value, list):
        return [lean(v, name) for v in value]
    return value


def number(x):
    """x as the engine writes an f32: the shortest decimal that reads back the same, without an exponent."""
    return format(Decimal(repr(f32_repr(x) + 0.0)).normalize(), "f")


def text(value):
    """A file's JSON as the engine writes it (mech.rig_save): each record of a list on its own line."""
    if isinstance(value, (dict, list)):
        pairs = value.items() if isinstance(value, dict) else ((None, v) for v in value)
        parts = [text(v) if k is None else f"{json.dumps(k)}:{text(v)}" for k, v in pairs]
        lines = bool(parts) and (any("\n" in p for p in parts) if isinstance(value, dict) else isinstance(value[0], dict))
        open_, close = "{}" if isinstance(value, dict) else "[]"
        return f"{open_}\n" + ",\n".join(parts) + f"\n{close}" if lines else open_ + ",".join(parts) + close
    if isinstance(value, float):
        return number(value)
    return json.dumps(value)


def easing_to_engine(easing):
    return easing.replace("EASE_", "")


def easing_to_blender(easing):
    return easing if easing == "AUTO" else "EASE_" + easing
