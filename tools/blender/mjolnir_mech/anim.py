"""Clips are Blender's actions, as the engine reads them: every key with its handles, interpolation, easing and
extrapolation, and a Cycles modifier. Nothing is sampled; what cannot be written as it is refuses the export.

A clip is the actions named `clip|object` of the objects it moves: each object's own keys, so a part (a leg, a tail) is a
clip of its objects alone and parts mix by name."""
import bpy

from . import convert

# the parameters of a key only its interpolation reads
EASE_PARAMS = {"BACK": ["back"], "ELASTIC": ["amplitude", "period"]}
SEPARATOR = "|"


class ExportError(Exception):
    pass


def action_name(clip, piece):
    return f"{clip}{SEPARATOR}{piece}"


def fcurves(action):
    """Every F-curve of an action, whichever of Blender's action layouts it has."""
    if hasattr(action, "layers"):
        return [fc for layer in action.layers for strip in layer.strips for bag in strip.channelbags for fc in bag.fcurves]
    return list(action.fcurves)


def new_fcurve(action, data_path, index, group):
    if hasattr(action, "layers"):
        if not action.slots:
            action.slots.new(id_type="OBJECT", name="Mech")
        if not action.layers:
            action.layers.new("Layer").strips.new(type="KEYFRAME")
        bag = action.layers[0].strips[0].channelbag(action.slots[0], ensure=True)
        return bag.fcurves.new(data_path, index=index, group_name=group)
    return action.fcurves.new(data_path, index=index, action_group=group)


def assign(obj, action):
    obj.animation_data_create()
    obj.animation_data.action = action
    if hasattr(obj.animation_data, "action_slot") and getattr(action, "slots", None):
        obj.animation_data.action_slot = action.slots[0]


def _key(kp, sign):
    return {
        "frame": kp.co[0],
        "value": sign * kp.co[1],
        "left": [kp.handle_left[0], sign * kp.handle_left[1]],
        "right": [kp.handle_right[0], sign * kp.handle_right[1]],
        "interpolation": kp.interpolation,
        "easing": convert.easing_to_engine(kp.easing),
        **{p: getattr(kp, p) for p in EASE_PARAMS.get(kp.interpolation, [])},
        "handles": [kp.handle_left_type, kp.handle_right_type],
        "kind": kp.type,
    }


def _curve(fc, piece, axis, first, mods):
    cycles = mods[0] if mods else None
    return {
        "piece": piece,
        "axis": axis,
        "first": first,
        "count": len(fc.keyframe_points),
        "extrapolation": fc.extrapolation,
        "smoothing": fc.auto_smoothing,
        "before": cycles.mode_before if cycles else "NONE",
        "after": cycles.mode_after if cycles else "NONE",
        "before_cycles": cycles.cycles_before if cycles else 0,
        "after_cycles": cycles.cycles_after if cycles else 0,
    }


def export_clip(name, actions, scene, free):
    """The clip `name` is: `actions` are (piece, action) pairs; `free` is the set of (piece, engine axis) that move."""
    problems, curves, keys = [], [], []
    low, high = None, None
    for piece, action in sorted(actions, key=lambda pa: pa[0]):
        found = []
        for fc in fcurves(action):
            key = (fc.data_path, fc.array_index)
            if key not in convert.CHANNELS:
                problems.append(f"{action.name}: {fc.data_path} is not a location or rotation_euler of the piece")
                continue
            found.append((convert.CHANNELS[key], fc))
        for (axis, sign), fc in sorted(found, key=lambda t: convert.AXES.index(t[0][0])):
            label = f"{action.name}: {axis}"
            if (piece, axis) not in free:
                problems.append(f"{label} is locked; a locked axis cannot move")
            mods = list(fc.modifiers)
            problems += [f"{label} has a {m.type} modifier; only Cycles can be exported" for m in mods if m.type != "CYCLES"]
            if len(mods) > 1:
                problems.append(f"{label} has more than one modifier")
            curves.append(_curve(fc, piece, axis, len(keys), [m for m in mods if m.type == "CYCLES"]))
            keys += [_key(kp, sign) for kp in fc.keyframe_points]
        start, end = action.frame_range
        low, high = (start if low is None else min(low, start)), (end if high is None else max(high, end))
    if problems:
        raise ExportError("\n".join(problems))
    return {"name": name, "fps": float(scene.render.fps), "fps_base": float(scene.render.fps_base), "range": [low or 0.0, high or 0.0], "curves": curves, "keys": keys}


def import_clip(clip, scene):
    """The actions of a clip, one for each object it moves, by object name."""
    made = {}
    scene.render.fps, scene.render.fps_base = int(clip["fps"]), clip["fps_base"]
    for c in clip["curves"]:
        piece = c["piece"]
        if piece not in made:
            name = action_name(clip["name"], piece)
            stale = bpy.data.actions.get(name)
            if stale:
                bpy.data.actions.remove(stale)
            made[piece] = bpy.data.actions.new(name)
            made[piece].use_fake_user = True
            made[piece].use_frame_range = True
            made[piece].frame_start, made[piece].frame_end = clip["range"]
        prop, index = convert.BLENDER_CHANNEL[c["axis"]]
        sign = convert.CHANNELS[(prop, index)][1]
        fc = new_fcurve(made[piece], prop, index, piece)
        fc.extrapolation = c["extrapolation"]
        fc.auto_smoothing = c["smoothing"]
        points = clip["keys"][c["first"]:c["first"] + c["count"]]
        fc.keyframe_points.add(len(points))
        for kp, k in zip(fc.keyframe_points, points):
            kp.interpolation = k["interpolation"]
            kp.easing = convert.easing_to_blender(k["easing"])
            for p in EASE_PARAMS.get(k["interpolation"], []):
                setattr(kp, p, k[p])
            kp.type = k["kind"]
            kp.handle_left_type, kp.handle_right_type = k["handles"]
            kp.co = (k["frame"], sign * k["value"])
            kp.handle_left = (k["left"][0], sign * k["left"][1])
            kp.handle_right = (k["right"][0], sign * k["right"][1])
        if c["before"] != "NONE" or c["after"] != "NONE":
            m = fc.modifiers.new("CYCLES")
            m.mode_before, m.mode_after = c["before"], c["after"]
            m.cycles_before, m.cycles_after = c["before_cycles"], c["after_cycles"]
    return made
