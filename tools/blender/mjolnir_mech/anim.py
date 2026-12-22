"""Clips are Blender's actions, as the engine reads them: every key with its handles, interpolation, easing and
extrapolation, and a Cycles modifier. Nothing is sampled; what cannot be written as it is refuses the export.

A clip is one action on the mech's armature, named for the clip, keying the location and rotation_euler of its bones."""
import re

import bpy

from . import convert

# the parameters of a key only its interpolation reads
EASE_PARAMS = {"BACK": ["back"], "ELASTIC": ["amplitude", "period"]}
MARK = "mech_clip"
PATH = re.compile(r'^pose\.bones\["(.+)"\]\.(location|rotation_euler)$')


class ExportError(Exception):
    pass


def fcurves(action):
    """Every F-curve of an action, whichever of Blender's action layouts it has."""
    if hasattr(action, "layers"):
        return [fc for layer in action.layers for strip in layer.strips for bag in strip.channelbags for fc in bag.fcurves]
    return list(action.fcurves)


def clips(scene=None):
    """The actions that are the mech's clips, by name."""
    return sorted((a for a in bpy.data.actions if a.get(MARK)), key=lambda a: a.name)


def data_path(bone, prop):
    return f'pose.bones["{bone}"].{prop}'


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


def _key(kp):
    return {
        "frame": kp.co[0],
        "value": kp.co[1],
        "left": list(kp.handle_left),
        "right": list(kp.handle_right),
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


def export_clip(action, scene, free):
    """The clip `action` is; `free` is the set of (bone, engine axis) that move."""
    problems, found = [], []
    for fc in fcurves(action):
        m = PATH.match(fc.data_path)
        if m is None:
            problems.append(f"{action.name}: {fc.data_path} is not a location or rotation_euler of a bone")
            continue
        found.append((m.group(1), convert.CHANNELS[(m.group(2), fc.array_index)], fc))
    curves, keys = [], []
    for bone, axis, fc in sorted(found, key=lambda t: (t[0], convert.AXES.index(t[1]))):
        label = f"{action.name}: {bone} {axis}"
        if (bone, axis) not in free:
            problems.append(f"{label} is locked; a locked axis cannot move")
        mods = list(fc.modifiers)
        problems += [f"{label} has a {m.type} modifier; only Cycles can be exported" for m in mods if m.type != "CYCLES"]
        if len(mods) > 1:
            problems.append(f"{label} has more than one modifier")
        curves.append(_curve(fc, bone, axis, len(keys), [m for m in mods if m.type == "CYCLES"]))
        keys += [_key(kp) for kp in fc.keyframe_points]
    if problems:
        raise ExportError("\n".join(problems))
    start, end = action.frame_range
    return {"name": action.name, "fps": float(scene.render.fps), "fps_base": float(scene.render.fps_base), "range": [start, end], "curves": curves, "keys": keys}


def import_clip(clip, scene):
    """The action of a clip."""
    scene.render.fps, scene.render.fps_base = int(clip["fps"]), clip["fps_base"]
    stale = bpy.data.actions.get(clip["name"])
    if stale:
        bpy.data.actions.remove(stale)
    action = bpy.data.actions.new(clip["name"])
    action[MARK] = True
    action.use_fake_user = True
    action.use_frame_range = True
    action.frame_start, action.frame_end = clip["range"]
    for c in clip["curves"]:
        prop, index = convert.BLENDER_CHANNEL[c["axis"]]
        fc = new_fcurve(action, data_path(c["piece"], prop), index, c["piece"])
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
            kp.co = (k["frame"], k["value"])
            kp.handle_left = tuple(k["left"])
            kp.handle_right = tuple(k["right"])
        if c["before"] != "NONE" or c["after"] != "NONE":
            m = fc.modifiers.new("CYCLES")
            m.mode_before, m.mode_after = c["before"], c["after"]
            m.cycles_before, m.cycles_after = c["before_cycles"], c["after_cycles"]
    return action
