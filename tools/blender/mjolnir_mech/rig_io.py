"""A rig (the engine's mech.Rig, a .mech file) as one armature and back, block for block.

A bone is a bone at its rest. A node is a mesh object parented to its bone, placed in the bone's frame by its location,
rotation and scale, and by its parent inverse where its placement shears, which no location, rotation and scale can. A
channel is an unlocked rotation_euler or location index of a pose bone, its stops a Limit constraint. A driver is a
driver. A clip is an action.
"""
import json
import re

import bpy
import mathutils

from . import anim, convert, units

MECH = "Mech"
BONE_LENGTH = 0.2
VARIABLE = re.compile(r'^pose\.bones\["(.+)"\]\.(rotation_euler|location)\[(\d)\]$')


def collection(scene):
    coll = bpy.data.collections.get(MECH)
    if coll is None:
        coll = bpy.data.collections.new(MECH)
        scene.collection.children.link(coll)
    return coll


def armature(scene):
    coll = bpy.data.collections.get(MECH)
    return next((o for o in coll.objects if o.type == "ARMATURE"), None) if coll else None


def nodes(arm):
    """The rig's nodes in order: the mesh objects riding its bones, by name."""
    return sorted((o for o in arm.children if o.type == "MESH"), key=lambda o: o.name)


def channel_path(bone, axis):
    prop, index = convert.axis_path(axis)
    return f'pose.bones["{bone}"].{prop}', index


def _stops(pose_bone, channels):
    for prop, kind in (("rotation_euler", "LIMIT_ROTATION"), ("location", "LIMIT_LOCATION")):
        held = [(i, c) for i, c in channels if convert.axis_path(c["axis"])[0] == prop and c["lo"] < c["hi"]]
        if not held:
            continue
        limit = pose_bone.constraints.new(kind)
        limit.owner_space = "LOCAL"
        for i, c in held:
            name = "xyz"[convert.axis_path(c["axis"])[1]]
            for flag in ([f"use_limit_{name}"] if kind == "LIMIT_ROTATION" else [f"use_min_{name}", f"use_max_{name}"]):
                setattr(limit, flag, True)
            setattr(limit, f"min_{name}", c["lo"])
            setattr(limit, f"max_{name}", c["hi"])


def show_base(arm):
    """Pose every bone at its channels' bases."""
    for b in arm.pose.bones:
        b.rotation_euler, b.location = b.mjolnir_base[:3], b.mjolnir_base[3:]


class RigError(Exception):
    pass


def read(context, rig):
    """Make the scene's armature the rig (a dict), in place of the one it had: its clips become the actions exported as
    clips, in place of those."""
    scene = context.scene
    names = [b["name"] for b in rig["bones"]]
    twice = sorted({n for n in names if names.count(n) > 1})
    if twice:
        raise RigError(f"bones share a name, which Blender cannot hold: {', '.join(twice)}")
    if context.object and context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    coll = collection(scene)
    for o in list(coll.objects):
        bpy.data.objects.remove(o)
    data = bpy.data.armatures.new(MECH)
    arm = bpy.data.objects.new(MECH, data)
    coll.objects.link(arm)
    context.view_layer.objects.active = arm

    bones = rig["bones"]
    world = []
    bpy.ops.object.mode_set(mode="EDIT")
    for b in bones:
        world.append((world[b["parent"]] if b["parent"] >= 0 else mathutils.Matrix.Identity(4)) @ convert.matrix(b["rest"]))
        e = data.edit_bones.new(b["name"])
        e.head, e.tail = (0, 0, 0), (0, BONE_LENGTH, 0)
        e.matrix = convert.C4 @ world[-1]
        e.use_deform = False
        if b["parent"] >= 0:
            e.parent = data.edit_bones[bones[b["parent"]]["name"]]
    bpy.ops.object.mode_set(mode="OBJECT")

    channels = rig["channels"]
    for k, b in enumerate(bones):
        pb = arm.pose.bones[b["name"]]
        own = [(i, c) for i, c in enumerate(channels) if c["bone"] == k]
        moves = {convert.AXES.index(c["axis"]) for _, c in own}
        pb.rotation_mode = convert.BONE_EULER_ORDER
        pb.lock_rotation = [i not in moves for i in range(3)]
        pb.lock_location = [i + 3 not in moves for i in range(3)]
        pb.lock_scale = (True, True, True)
        _stops(pb, own)
        for _, c in own:
            pb.mjolnir_base[convert.AXES.index(c["axis"])] = c["base"]
    show_base(arm)

    context.view_layer.update()
    for i, n in enumerate(rig["nodes"]):
        o = bpy.data.objects.new(f"node{i:04d}", units.unit_mesh(n["unit"], n["param"]))
        coll.objects.link(o)
        o.parent, o.parent_type, o.parent_bone = arm, "BONE", bones[n["bone"]]["name"]
        placed = convert.matrix(n["local"]) @ units.seat(n["unit"], n["param"]).inverted()
        o.matrix_basis = mathutils.Matrix.LocRotScale(*placed.decompose())
        o.matrix_parent_inverse = mathutils.Matrix.Translation((0, -BONE_LENGTH, 0)) @ placed @ o.matrix_basis.inverted()
        o.mjolnir_node["unit"], o.mjolnir_node["param"], o.mjolnir_node.glow = units.UNITS.index(n["unit"]), n["param"], n["glow"]

    named = [(bones[c["bone"]]["name"], c["axis"]) for c in channels]
    for d in rig["drivers"]:
        driver = arm.driver_add(*channel_path(*named[d["channel"]])).driver
        driver.type = "SCRIPTED"
        for v in d["vars"]:
            var = driver.variables.new()
            var.name, var.type = v["name"], "SINGLE_PROP"
            path, index = channel_path(*named[v["channel"]])
            var.targets[0].id, var.targets[0].data_path = arm, f"{path}[{index}]"
        driver.expression = d["expression"]
    for a in [a for a in bpy.data.actions if a.mjolnir_export]:
        bpy.data.actions.remove(a)
    for clip in rig["clips"]:
        anim.import_clip(clip, scene)
    return arm


def _order(data):
    """The armature's bones, each after its parent, otherwise as Blender keeps them."""
    out, placed = [], set()

    def place(b):
        if b.name in placed:
            return
        if b.parent:
            place(b.parent)
        placed.add(b.name)
        out.append(b)

    for b in data.bones:
        place(b)
    return out


def _limits(pose_bone):
    """(lo, hi) of each axis the bone's Limit constraints hold, by engine Axis."""
    out = {}
    for c in pose_bone.constraints:
        for k, name in enumerate("xyz"):
            if c.type == "LIMIT_ROTATION" and getattr(c, f"use_limit_{name}"):
                out[convert.AXES[k]] = (getattr(c, f"min_{name}"), getattr(c, f"max_{name}"))
            if c.type == "LIMIT_LOCATION" and getattr(c, f"use_min_{name}") and getattr(c, f"use_max_{name}"):
                out[convert.AXES[k + 3]] = (getattr(c, f"min_{name}"), getattr(c, f"max_{name}"))
    return out


def write(context):
    """The scene's armature as a rig (a dict), every float as the engine's f32. Raises anim.ExportError or RigError
    where Blender holds what the engine cannot play."""
    scene = context.scene
    arm = armature(scene)
    if arm is None:
        raise RigError("the scene has no mech armature")
    anim.refuse_constraints(arm)
    anim.refuse_drivers(arm)
    problems = []
    order = _order(arm.data)
    index = {b.name: i for i, b in enumerate(order)}
    bones = []
    for b in order:
        above = b.parent.matrix_local if b.parent else convert.C4
        bones.append({"name": b.name, "parent": index[b.parent.name] if b.parent else -1, "rest": convert.flat(above.inverted() @ b.matrix_local)})

    channels, at = [], {}
    for b in order:
        pb = arm.pose.bones[b.name]
        if pb.rotation_mode != convert.BONE_EULER_ORDER and not all(pb.lock_rotation):
            problems.append(f"{b.name}: turns in {pb.rotation_mode}; the engine turns bones in {convert.BONE_EULER_ORDER} Euler")
        locked = list(pb.lock_rotation) + list(pb.lock_location)
        limits = _limits(pb)
        for k, axis in enumerate(convert.AXES):
            if locked[k]:
                continue
            lo, hi = limits.get(axis, (0.0, 0.0))
            at[(b.name, axis)] = len(channels)
            channels.append({"bone": index[b.name], "axis": axis, "lo": lo, "hi": hi, "base": pb.mjolnir_base[k]})

    def channel_of(path, owner):
        m = VARIABLE.match(path)
        found = m and at.get((m.group(1), convert.path_axis(m.group(2), int(m.group(3)))))
        if found is None:
            problems.append(f"{owner}: {path} is no channel of the rig")
        return found

    drivers = []
    for fc in arm.animation_data.drivers if arm.animation_data else ():
        target = channel_of(f"{fc.data_path}[{fc.array_index}]", "a driver")
        variables = []
        for v in fc.driver.variables:
            t = v.targets[0]
            if t.id != arm:
                problems.append(f"driver of {fc.data_path}[{fc.array_index}]: {v.name} reads {t.id.name if t.id else 'nothing'}, not the armature")
            variables.append({"name": v.name, "channel": channel_of(t.data_path, f"driver of {fc.data_path}[{fc.array_index}]")})
        drivers.append({"channel": target, "expression": fc.driver.expression, "vars": variables})
    drivers.sort(key=lambda d: d["channel"] if d["channel"] is not None else -1)

    placed = []
    for o in nodes(arm):
        if o.parent_type != "BONE" or o.parent_bone not in index:
            problems.append(f"{o.name}: a node rides a bone; it is parented to {o.parent_type.lower()} {o.parent_bone}")
            continue
        held = mathutils.Matrix.Translation((0, arm.data.bones[o.parent_bone].length, 0)) @ o.matrix_parent_inverse
        p = o.mjolnir_node
        placed.append({"bone": index[o.parent_bone], "unit": p.unit, "param": p.param, "glow": p.glow, "local": convert.flat(held @ o.matrix_basis @ units.seat(p.unit, p.param))})
    if problems:
        raise RigError("\n".join(problems))

    keyed = set(at)
    clips = [anim.export_clip(a, scene, keyed) for a in sorted(bpy.data.actions, key=lambda a: a.name) if a.mjolnir_export and anim.fcurves(a)]
    return convert.clean({"bones": bones, "nodes": placed, "channels": channels, "drivers": drivers, "clips": clips})


def parse(path):
    """The rig a .mech file holds, every field there."""
    with open(path) as f:
        return convert.full(json.load(f))


def load(context, path):
    return read(context, parse(path))


def save(context, path):
    rig = write(context)
    with open(path, "w") as f:
        f.write(convert.text(convert.lean(rig)) + "\n")
    return rig
