"""Blender's keyframes and F-curves, as the engine reads them: every key with its handles, interpolation, easing and
extrapolation, and a Cycles modifier. Nothing is sampled; what cannot be written as it is refuses the export."""
import re

import bpy

from . import convert

PATH = re.compile(r'^pose\.bones\["(.+)"\]\.(rotation_euler|location)$')
ENGINE_CYCLE = {"NONE": "NONE", "REPEAT": "REPEAT", "REPEAT_OFFSET": "REPEAT_OFFSET", "MIRROR": "MIRROR"}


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
        "back": kp.back,
        "amplitude": kp.amplitude,
        "period": kp.period,
        "handles": [kp.handle_left_type, kp.handle_right_type],
        "kind": kp.type,
    }


def _curve(fc, bone, component, first, mods):
    cycles = mods[0] if mods else None
    return {
        "joint": bone,
        "component": component,
        "first": first,
        "count": len(fc.keyframe_points),
        "extrapolation": fc.extrapolation,
        "smoothing": fc.auto_smoothing,
        "before": cycles.mode_before if cycles else "NONE",
        "after": cycles.mode_after if cycles else "NONE",
        "before_cycles": cycles.cycles_before if cycles else 0,
        "after_cycles": cycles.cycles_after if cycles else 0,
    }


def export_clip(action, scene, slots):
    """The clip an action is. `slots` is convert.value_slots of the built body: which components each bone can move."""
    movable = {(name, component) for name, component, _ in slots.values()}
    problems, curves, keys = [], [], []
    found = [(m.group(1), convert.component_of(m.group(2), fc.array_index), fc) for fc in fcurves(action) if (m := PATH.match(fc.data_path))]
    others = [fc.data_path for fc in fcurves(action) if not PATH.match(fc.data_path)]
    problems += [f"{action.name}: {p} is not a bone's rotation_euler or location" for p in others]
    for bone, component, fc in sorted(found, key=lambda t: (t[0], convert.COMPONENTS.index(t[1]))):
        label = f"{action.name}: {bone} {component}"
        if (bone, component) not in movable:
            problems.append(f"{label} is not something that bone can move")
        mods = list(fc.modifiers)
        problems += [f"{label} has a {m.type} modifier; only Cycles can be exported" for m in mods if m.type != "CYCLES"]
        if len(mods) > 1:
            problems.append(f"{label} has more than one modifier")
        curves.append(_curve(fc, bone, component, len(keys), [m for m in mods if m.type == "CYCLES"]))
        keys += [_key(kp) for kp in fc.keyframe_points]
    if problems:
        raise ExportError("\n".join(problems))
    start, end = action.frame_range
    return {"name": action.name, "fps": float(scene.render.fps), "fps_base": float(scene.render.fps_base), "range": [start, end], "curves": curves, "keys": keys}


def export_clips(scene, built):
    slots = convert.value_slots(built["frames"])
    return [export_clip(a, scene, slots) for a in bpy.data.actions if a.mjolnir_export and fcurves(a)]


def import_clip(clip, scene):
    stale = bpy.data.actions.get(clip["name"])
    if stale:
        bpy.data.actions.remove(stale)
    action = bpy.data.actions.new(clip["name"])
    action.use_fake_user = True
    scene.render.fps, scene.render.fps_base = int(clip["fps"]), clip["fps_base"]
    for c in clip["curves"]:
        path, index = convert.component_to_path(c["component"])
        fc = new_fcurve(action, f'pose.bones["{c["joint"]}"].{path}', index, c["joint"])
        fc.extrapolation = c["extrapolation"]
        fc.auto_smoothing = c["smoothing"]
        points = clip["keys"][c["first"]:c["first"] + c["count"]]
        fc.keyframe_points.add(len(points))
        for kp, k in zip(fc.keyframe_points, points):
            kp.interpolation = k["interpolation"]
            kp.easing = convert.easing_to_blender(k["easing"])
            kp.back, kp.amplitude, kp.period = k["back"], k["amplitude"], k["period"]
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
