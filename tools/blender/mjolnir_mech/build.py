"""Build: what the engine makes of the design, as an armature a person can pose and key, with its pieces riding the bones."""
import json
import os
import tempfile

import bpy
import mathutils

from . import anim, cli, convert, io_mech, restrict, units

BUILD = "Build"
BONE_LENGTH = 0.2
# engine axes to Blender's, as a matrix: a placement in the engine's world is C4 @ placement here
C4 = mathutils.Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))


def matrix(flat):
    return mathutils.Matrix([flat[i:i + 4] for i in range(0, 16, 4)])


def armature(scene):
    coll = bpy.data.collections.get(BUILD)
    return next((o for o in coll.objects if o.type == "ARMATURE"), None) if coll else None


def stance_apply(arm, built, pose):
    """Pose the armature by `pose` (mech.Amount list): an engine value is the bone's angle or distance times its turn."""
    channels = {c["name"]: c for c in built["channels"]}
    slots = convert.value_slots(built["frames"])
    for a in pose:
        c = channels.get(a["name"])
        for k, v in enumerate(a["values"][:c["count"]] if c else []):
            name, component, turn = slots[c["first"] + k]
            path, index = convert.component_to_path(component)
            getattr(arm.pose.bones[name], path)[index] = v * turn


def stance_read(arm, built):
    """The armature as it is posed, as a mech.Amount list."""
    slots = convert.value_slots(built["frames"])
    values = {}
    for i, (name, component, turn) in slots.items():
        path, index = convert.component_to_path(component)
        values[i] = getattr(arm.pose.bones[name], path)[index] * turn
    out = []
    for c in built["channels"]:
        v = [values.get(c["first"] + k, 0.0) for k in range(c["count"])]
        if any(v):
            out.append({"name": c["name"], "values": v})
    return out


def build(context):
    scene = context.scene
    if context.object and context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    path = os.path.join(tempfile.mkdtemp(prefix="mech"), "design.mech")
    io_mech.write(scene, path)
    built = cli.run(["build", path])
    scene.mjolnir_built = json.dumps({"frames": built["frames"], "channels": built["channels"]})
    frames = built["frames"]

    coll = bpy.data.collections.get(BUILD)
    if coll is None:
        coll = bpy.data.collections.new(BUILD)
        scene.collection.children.link(coll)
    action = None
    for o in list(coll.objects):
        if o.type == "ARMATURE" and o.animation_data:
            action = o.animation_data.action
        bpy.data.objects.remove(o)

    data = bpy.data.armatures.new(BUILD)
    arm = bpy.data.objects.new(BUILD, data)
    coll.objects.link(arm)
    context.view_layer.objects.active = arm
    bpy.ops.object.mode_set(mode="EDIT")
    for f in frames:
        bone = data.edit_bones.new(f["name"])
        bone.head, bone.tail = (0, 0, 0), (0, BONE_LENGTH, 0)
        bone.matrix = C4 @ matrix(f["rest"])
        bone.use_deform = False
        if f["parent"] >= 0:
            bone.parent = data.edit_bones[frames[f["parent"]]["name"]]
    bpy.ops.object.mode_set(mode="OBJECT")
    for f in frames:
        restrict.restrict(arm.pose.bones[f["name"]], f)

    context.view_layer.update()
    for i, p in enumerate(built["pieces"]):
        u = built["units"][p["unit"]]
        o = bpy.data.objects.new(f"piece{i:04d}", units.piece_mesh(u["unit"], u["param"], u["mesh"]))
        coll.objects.link(o)
        frame = frames[p["frame"]]
        bone = arm.pose.bones[frame["name"]]
        held = bone.matrix.copy()
        held.translation = bone.tail
        o.parent, o.parent_type, o.parent_bone = arm, "BONE", frame["name"]
        o.matrix_parent_inverse = (arm.matrix_world @ held).inverted()
        o.matrix_basis = C4 @ matrix(frame["rest"]) @ matrix(p["local"])

    stance_apply(arm, built, json.loads(scene.mjolnir_pose))
    clips = [a for a in bpy.data.actions if a.mjolnir_export and anim.fcurves(a)]
    if action or clips:
        anim.assign(arm, action or clips[0])
    return arm
