"""Where the engine's numbers and Blender's differ, and nowhere else.

The engine is Y-up: a placement there is C4 @ placement here. Below the armature's root nothing differs: a bone's own
axes are the engine bone's, and its channels are the Euler angles and location Blender shows.
"""
import json
import struct
from decimal import Decimal

import mathutils

C4 = mathutils.Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))
# a unit stands on its origin in Blender: its height (the engine's y) up Blender's z, lifted by `lift` onto z = 0
SEAT_TURN = mathutils.Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))
# the engine turns a bone about x, then y, then z, each about the turned axes: Rx @ Ry @ Rz, Blender's ZYX
BONE_EULER_ORDER = "ZYX"
AXES = ["ROTATE_X", "ROTATE_Y", "ROTATE_Z", "MOVE_X", "MOVE_Y", "MOVE_Z"]


def seat(lift):
    """The engine's unit space as Blender's meshes have it: turned upright and lifted by `lift`."""
    return mathutils.Matrix.Translation((0, 0, lift)) @ SEAT_TURN


def axis_path(axis):
    """The pose bone property and index an engine Axis is."""
    i = AXES.index(axis)
    return ("rotation_euler" if i < 3 else "location"), i % 3


def path_axis(prop, index):
    return AXES[index + (3 if prop == "location" else 0)]


def matrix(flat):
    """The engine's matrix, kept column by column."""
    return mathutils.Matrix([flat[i:i + 4] for i in range(0, 16, 4)]).transposed()


def flat(m):
    """The engine's matrix of m; float noise about 0 is 0."""
    return [m[r][c] if abs(m[r][c]) > 1e-6 else 0.0 for c in range(4) for r in range(4)]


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


# every field of a rig and of each of its records at the engine's zero value, which a file leaves out and reads back as it is
RECORDS = {
    "": {"bones": [], "nodes": [], "channels": [], "drivers": [], "clips": []},
    "bones": {"name": "", "parent": 0, "rest": [0.0] * 16},
    "nodes": {"bone": 0, "unit": "BOX", "param": 0.0, "glow": 0.0, "local": [0.0] * 16},
    "channels": {"bone": 0, "axis": "ROTATE_X", "lo": 0.0, "hi": 0.0, "base": 0.0},
    "drivers": {"channel": 0, "expression": "", "vars": []},
    "vars": {"name": "", "channel": 0},
    "clips": {"name": "", "fps": 0.0, "fps_base": 0.0, "range": [0.0, 0.0], "curves": [], "keys": []},
    "curves": {"bone": "", "axis": "ROTATE_X", "first": 0, "count": 0, "extrapolation": "CONSTANT", "smoothing": "NONE",
               "before": "NONE", "after": "NONE", "before_cycles": 0, "after_cycles": 0},
    "keys": {"frame": 0.0, "value": 0.0, "left": [0.0, 0.0], "right": [0.0, 0.0], "interpolation": "BEZIER", "easing": "AUTO",
             "back": 0.0, "amplitude": 0.0, "period": 0.0, "handles": ["AUTO_CLAMPED", "AUTO_CLAMPED"], "kind": "KEYFRAME"},
}


def full(value, name=""):
    """A rig as a file has it, every field it leaves out filled with its zero."""
    if isinstance(value, dict):
        return {k: full(v, k) for k, v in {**RECORDS.get(name, {}), **value}.items()}
    if isinstance(value, list):
        return [full(v, name) for v in value]
    return value


def lean(value, name=""):
    """A rig with every field at its zero left out, in the engine's field order."""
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
    """A rig's JSON as the engine writes it (mech.rig_save): each record of a list on its own line."""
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
