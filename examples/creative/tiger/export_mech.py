import math
import os
import re
import runpy
import sys

import bpy

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
OUT = sys.argv[sys.argv.index("--") + 1]

sys.argv = ["blender", "--", os.path.join(os.path.dirname(OUT), "quadruped.blend")]
runpy.run_path(os.path.join(HERE, "quadruped.py"), run_name="__main__")

sys.path.insert(0, os.path.join(ROOT, "tools", "blender"))
import mjolnir_mech
from mjolnir_mech import anim, pieces

mjolnir_mech.register()
ctx = bpy.context
organic = bpy.data.objects["Quadruped"]
twin = bpy.data.objects["Quadruped.mech"]
for o in list(organic.children_recursive) + [organic]:
    bpy.data.objects.remove(o)
twin.name = pieces.MECH
twin.pose.bones["root"].location.x = 0.0
ctx.view_layer.objects.active = twin

by_bone = {}
for o in twin.children:
    if o.parent_type == "BONE" and o.type == "MESH":
        by_bone.setdefault(o.parent_bone, []).append(o)
bpy.ops.object.mode_set(mode="EDIT")
extra = []
for bone, meshes in by_bone.items():
    for o in sorted(meshes, key=lambda o: not o.name.startswith(bone))[1:]:
        src = twin.data.edit_bones[bone]
        eb = twin.data.edit_bones.new(re.sub(r"\.\d{3}$", "", o.name))
        eb.head, eb.tail, eb.roll = src.head, src.tail, src.roll
        eb.parent = src
        eb.use_connect = False
        eb.use_inherit_rotation = src.use_inherit_rotation
        extra.append((o, eb.name))
bpy.ops.object.mode_set(mode="OBJECT")
for o, name in extra:
    o.parent_bone = name
    o.parent_type = "BONE"

turned = {}
for fc in list(twin.animation_data.drivers):
    name = re.match(r'^pose\.bones\["(.+)"\]\.rotation_axis_angle$', fc.data_path).group(1)
    expression, kept = fc.driver.expression, []
    for v in fc.driver.variables:
        t = v.targets[0]
        prop = re.match(r'^pose\.bones\["(.+)"\]\["(.+)"\]$', t.data_path)
        if prop:
            expression = re.sub(rf"\b{v.name}\b", repr(float(twin.pose.bones[prop.group(1)][prop.group(2)])), expression)
        else:
            kept.append((v.name, t.data_path))
    turned[name] = (tuple(twin.pose.bones[name].rotation_axis_angle)[1:], expression, kept)
    twin.driver_remove(fc.data_path, fc.array_index)
for name, (up, expression, kept) in turned.items():
    pb = twin.pose.bones[name]
    pb.rotation_mode = "XYZ"
    pb.rotation_euler = (0, 0, 0)
    for axis, weight in enumerate(up):
        if abs(weight) < 1e-3:
            continue
        driver = pb.driver_add("rotation_euler", axis).driver
        driver.type = "SCRIPTED"
        driver.expression = f"{weight:.5f} * ({expression})"
        for vname, path in kept:
            var = driver.variables.new()
            var.name, var.type = vname, "SINGLE_PROP"
            var.targets[0].id = twin
            var.targets[0].data_path = path

actions = (bpy.data.actions["Walk"], bpy.data.actions["Pounce"])
moved = {m.group(1) for a in actions for fc in anim.fcurves(a) for m in [re.match(r'^pose\.bones\["(.+)"\]\.location$', fc.data_path)] if m}
moved |= {pb.name for pb in twin.pose.bones if any(c.type == "LIMIT_DISTANCE" for c in pb.constraints)}
for pb in twin.pose.bones:
    if pb.name not in moved:
        pb.lock_location = (True, True, True)
for a in actions:
    a[anim.MARK] = True
ctx.scene.frame_set(0)
pieces.save(ctx, OUT)
