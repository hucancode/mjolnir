"""Where the engine's numbers and Blender's differ, and nowhere else.

The engine is Y-up: a point there is C4 @ the point here, so a frame there is C4 @ frame @ C4.inverted(). A turn about
Blender's x, y, z is a turn about the engine's x, -z, y; a slide the same. Hence the engine's axis and sign of each of
Blender's six location and rotation_euler channels (CHANNELS), and the engine's Euler order of Blender's (engine_order).
"""
import json
import struct
from decimal import Decimal

import mathutils

C4 = mathutils.Matrix(((1, 0, 0, 0), (0, 0, 1, 0), (0, -1, 0, 0), (0, 0, 0, 1)))
C4_INVERSE = C4.inverted()

# Blender's (property, index) to the engine's axis name and the sign its value takes
CHANNELS = {
    ("rotation_euler", 0): ("ROTATE_X", 1), ("rotation_euler", 1): ("ROTATE_Z", -1), ("rotation_euler", 2): ("ROTATE_Y", 1),
    ("location", 0): ("MOVE_X", 1), ("location", 1): ("MOVE_Z", -1), ("location", 2): ("MOVE_Y", 1),
}
AXES = ["ROTATE_X", "ROTATE_Y", "ROTATE_Z", "MOVE_X", "MOVE_Y", "MOVE_Z"]
# the engine's axis index of each of Blender's x, y, z
TO_ENGINE = [0, 2, 1]
SIGN = [1, -1, 1]
BLENDER_CHANNEL = {axis: key for key, (axis, _) in CHANNELS.items()}


def engine_order(order):
    """A Blender Euler order's letters turned into the engine's axes."""
    return "".join("XZY"["XYZ".index(c)] for c in order)


def blender_order(order):
    return "".join("XZY"["XYZ".index(c)] for c in order)


def engine_frame(m):
    return C4 @ m @ C4_INVERSE


def blender_frame(m):
    return C4_INVERSE @ m @ C4


def engine_vector(v):
    return [v[0], v[2], -v[1]]


def blender_vector(v):
    return [v[0], -v[2], v[1]]


def engine_values(values):
    """Blender's x, y, z values (turns or slides) as the engine's x, y, z."""
    out = [0.0] * 3
    for i in range(3):
        out[TO_ENGINE[i]] = SIGN[i] * values[i]
    return out


def blender_values(values):
    return [SIGN[i] * values[TO_ENGINE[i]] for i in range(3)]


def engine_flags(flags):
    out = [False] * 3
    for i in range(3):
        out[TO_ENGINE[i]] = flags[i]
    return out


def blender_flags(flags):
    return [flags[TO_ENGINE[i]] for i in range(3)]


def engine_stops(lo, hi):
    """Blender's stops (per x, y, z) as the engine's: a flipped axis swaps and negates its ends."""
    out_lo, out_hi = [0.0] * 3, [0.0] * 3
    for i in range(3):
        a, b = SIGN[i] * lo[i], SIGN[i] * hi[i]
        out_lo[TO_ENGINE[i]], out_hi[TO_ENGINE[i]] = min(a, b), max(a, b)
    return out_lo, out_hi


def blender_stops(lo, hi):
    out_lo, out_hi = [0.0] * 3, [0.0] * 3
    for i in range(3):
        a, b = SIGN[i] * lo[TO_ENGINE[i]], SIGN[i] * hi[TO_ENGINE[i]]
        out_lo[i], out_hi[i] = min(a, b), max(a, b)
    return out_lo, out_hi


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
    "": {"pieces": [], "clips": [], "drivers": []},
    "pieces": {"name": "", "parent": 0, "rest_at": [0.0] * 3, "rest_turn": [0.0] * 3, "order": "XYZ",
               "pose": [0.0] * 6, "free": 0, "lo": [0.0] * 6, "hi": [0.0] * 6, "unit": "BOX", "param": 0.0, "material": "",
               "centre": [0.0] * 3, "size": [0.0] * 3,
               "mate": {"base": 0.0, "padding": 0.0, "disc": False, "hidden": False}},
    "mate": {"base": 0.0, "padding": 0.0, "disc": False, "hidden": False},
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
