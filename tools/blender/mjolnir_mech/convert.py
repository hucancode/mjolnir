"""Where the engine's numbers and Blender's differ, and nowhere else.

The engine is Y-up: (x, y, z) there is (x, -z, y) here. A rotation that the engine writes as Euler (ax, ay, az), turning
about x, then y, then z, is in Blender's axes a turn about x by ax, about Z by ay and about Y by -az: Euler order YZX
with angles (ax, -az, ay). Bones need none of this: their own axes are the frames' axes, carried over, so a bone's
ZYX Euler angles are the frame's. Scales follow the same permutation.
"""
import struct

SHAPE_EULER_ORDER = "YZX"
BONE_EULER_ORDER = "ZYX"
MIRROR_AXIS = {"NONE": None, "X": 0, "Y": 2, "Z": 1}


def to_blender(v):
    x, y, z = v
    return (x, -z, y)


def to_engine(v):
    x, y, z = v
    return (x, z, -y)


def euler_to_blender(angles):
    ax, ay, az = angles
    return (ax, -az, ay)


def euler_to_engine(angles):
    ex, ey, ez = angles
    return (ex, ez, -ey)


def scale_to_blender(size):
    sx, sy, sz = size
    return (sx, sz, sy)


scale_to_engine = scale_to_blender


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


def easing_to_engine(easing):
    return easing.replace("EASE_", "")


def easing_to_blender(easing):
    return easing if easing == "AUTO" else "EASE_" + easing


# a bone's curve: (data path, index) <-> the engine's Component
COMPONENTS = ["ROTATE_X", "ROTATE_Y", "ROTATE_Z", "MOVE_X", "MOVE_Y", "MOVE_Z"]
DATA_PATHS = ["rotation_euler"] * 3 + ["location"] * 3


def component_of(data_path, index):
    return COMPONENTS[index + (3 if data_path == "location" else 0)]


def component_to_path(component):
    i = COMPONENTS.index(component)
    return DATA_PATHS[i], i % 3


def value_slots(frames):
    """For each pose value of the engine, the (frame name, component, turn) that carries it."""
    slots = {}
    for f in frames:
        count = {"FIXED": 0, "PIN": 1, "SPIN": 1, "BALL": 3, "SLIDE": 3}[f["kind"]]
        for k in range(count):
            component = {"PIN": "ROTATE_X", "SPIN": "ROTATE_Y"}.get(f["kind"]) or COMPONENTS[k + (3 if f["kind"] == "SLIDE" else 0)]
            slots[f["first"] + k] = (f["name"], component, f["turn"][k])
    return slots
