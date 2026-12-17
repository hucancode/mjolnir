"""Clips are Blender's actions, as the engine reads them: every key with its handles, interpolation, easing and
extrapolation, and a Cycles modifier. Nothing is sampled; what cannot be written as it is refuses the export."""
import re

import bpy

from . import convert

PATH = re.compile(r'^pose\.bones\["(.+)"\]\.(rotation_euler|location)$')
STOPS = {"LIMIT_ROTATION", "LIMIT_LOCATION"}
# the parameters of a key only its interpolation reads
EASE_PARAMS = {"BACK": ["back"], "ELASTIC": ["amplitude", "period"]}


class ExportError(Exception):
    pass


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


def assign(arm, action):
    arm.animation_data_create()
    arm.animation_data.action = action
    if hasattr(arm.animation_data, "action_slot") and getattr(action, "slots", None):
        arm.animation_data.action_slot = action.slots[0]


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


def _curve(fc, bone, axis, first, mods):
    cycles = mods[0] if mods else None
    return {
        "bone": bone,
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


def export_clip(action, scene, channels):
    """The clip an action is. `channels` is every (bone, axis) the rig has a channel on, which a curve may move."""
    problems, curves, keys = [], [], []
    found = [(m.group(1), convert.path_axis(m.group(2), fc.array_index), fc) for fc in fcurves(action) if (m := PATH.match(fc.data_path))]
    problems += [f"{action.name}: {fc.data_path} is not a bone's rotation_euler or location" for fc in fcurves(action) if not PATH.match(fc.data_path)]
    for bone, axis, fc in sorted(found, key=lambda t: (t[0], convert.AXES.index(t[1]))):
        label = f"{action.name}: {bone} {axis}"
        if (bone, axis) not in channels:
            problems.append(f"{label} is not a channel of the rig")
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


def refuse_constraints(arm):
    """A channel's stops are the only constraint the engine has: no IK, no other constraint moves a bone."""
    problems = [f"{b.name}: a {c.type} constraint; a bone only has stops" for b in arm.pose.bones for c in b.constraints if c.type not in STOPS]
    if problems:
        raise ExportError("\n".join(problems))


def refuse_drivers(arm):
    """The engine's drivers are Blender's simple expressions of single properties; nothing else runs there."""
    own = set()
    if arm.animation_data:
        for fc in arm.animation_data.drivers:
            if fc.driver.type != "SCRIPTED" or not fc.driver.is_simple_expression or not all(v.type == "SINGLE_PROP" for v in fc.driver.variables):
                own.add(fc.data_path)
    if own:
        raise ExportError("\n".join(f"{p}: a driver that is not a simple expression of single properties" for p in sorted(own)))


def import_clip(clip, scene):
    stale = bpy.data.actions.get(clip["name"])
    if stale:
        bpy.data.actions.remove(stale)
    action = bpy.data.actions.new(clip["name"])
    action.use_fake_user = True
    scene.render.fps, scene.render.fps_base = int(clip["fps"]), clip["fps_base"]
    for c in clip["curves"]:
        prop, index = convert.axis_path(c["axis"])
        fc = new_fcurve(action, f'pose.bones["{c["bone"]}"].{prop}', index, c["bone"])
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
            kp.handle_left, kp.handle_right = k["left"], k["right"]
        if c["before"] != "NONE" or c["after"] != "NONE":
            m = fc.modifiers.new("CYCLES")
            m.mode_before, m.mode_after = c["before"], c["after"]
            m.cycles_before, m.cycles_after = c["before_cycles"], c["after_cycles"]
    action.use_frame_range = True
    action.frame_start, action.frame_end = clip["range"]
    return action
