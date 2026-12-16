"""A built armature moves only as the engine's joints do: each bone turns or slides on the axes its joint has, within its stops."""
from . import convert

AXES = {"PIN": (0,), "SPIN": (1,), "BALL": (0, 1, 2), "SLIDE": (0, 1, 2), "FIXED": ()}


def restrict(pose_bone, frame):
    kind = frame["kind"]
    axes = AXES[kind]
    turning, sliding = (axes, ()) if kind != "SLIDE" else ((), axes)
    pose_bone.rotation_mode = convert.BONE_EULER_ORDER
    pose_bone.lock_rotation = [i not in turning for i in range(3)]
    pose_bone.lock_location = [i not in sliding for i in range(3)]
    pose_bone.lock_scale = (True, True, True)
    ik_locked = [i not in turning for i in range(3)]
    pose_bone.lock_ik_x, pose_bone.lock_ik_y, pose_bone.lock_ik_z = ik_locked
    limits = {}
    for value, axis in enumerate(axes):
        lo, hi, turn = frame["lo"][value], frame["hi"][value], frame["turn"][value]
        if lo < hi:
            limits[axis] = (min(turn * lo, turn * hi), max(turn * lo, turn * hi))
    if limits:
        c = pose_bone.constraints.new("LIMIT_LOCATION" if sliding else "LIMIT_ROTATION")
        c.owner_space = "LOCAL"
        for axis, (low, high) in limits.items():
            name = "xyz"[axis]
            if sliding:
                setattr(c, f"use_min_{name}", True)
                setattr(c, f"use_max_{name}", True)
            else:
                setattr(c, f"use_limit_{name}", True)
                setattr(pose_bone, f"use_ik_limit_{name}", True)
                setattr(pose_bone, f"ik_min_{name}", low)
                setattr(pose_bone, f"ik_max_{name}", high)
            setattr(c, f"min_{name}", low)
            setattr(c, f"max_{name}", high)
