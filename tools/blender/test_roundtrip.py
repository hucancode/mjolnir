"""The add-on against the engine, headless:

    blender -b --python tools/blender/test_roundtrip.py -- bin/mech examples/creative/tiger/assets/tiger.mech

The armature the add-on builds must place every frame as the engine does at any pose within the stops, every F-curve must
evaluate in the engine as it does in Blender, and a file read and written again must come out the same.
"""
import json
import math
import os
import random
import subprocess
import sys
import tempfile

import bpy

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mjolnir_mech
from mjolnir_mech import anim, build, convert, io_mech

cli, source = sys.argv[sys.argv.index("--") + 1:][:2]
work = tempfile.mkdtemp(prefix="mechtest")

mjolnir_mech.register()
os.environ["MECH_CLI"] = os.path.abspath(cli)
scene = bpy.context.scene


def check(design, probe):
    path = os.path.join(work, "probe.json")
    with open(path, "w") as f:
        json.dump(probe, f)
    done = subprocess.run([os.path.abspath(cli), "check", design, path], capture_output=True, text=True)
    assert done.returncode == 0, done.stdout + done.stderr


def flat(m):
    return [m[r][c] for r in range(4) for c in range(4)]


io_mech.read(scene, source)
arm = build.build(bpy.context)
built = json.loads(scene.mjolnir_built)
assert len(arm.pose.bones) == len(built["frames"])
design = os.path.join(work, "design.mech")
io_mech.write(scene, design)

random.seed(1)
poses = []
for _ in range(8):
    for f in built["frames"]:
        bone = arm.pose.bones[f["name"]]
        for axis in build.restrict.AXES[f["kind"]]:
            lo, hi = f["lo"][axis], f["hi"][axis]
            value = random.uniform(lo, hi) if lo < hi else random.uniform(-1, 1)
            target = bone.location if f["kind"] == "SLIDE" else bone.rotation_euler
            target[axis] = value * f["turn"][axis]
    bpy.context.view_layer.update()
    poses.append({
        "values": convert.clean(build.stance_read(arm, built)),
        "frames": {b.name: flat(build.C4.inverted() @ (arm.matrix_world @ b.matrix)) for b in arm.pose.bones},
    })
check(design, {"poses": poses, "samples": []})

beyond = []
for _ in range(4):
    for f in built["frames"]:
        bone = arm.pose.bones[f["name"]]
        for axis in build.restrict.AXES[f["kind"]]:
            lo, hi = f["lo"][axis], f["hi"][axis]
            value = random.choice([lo - 0.3, hi + 0.3, lo, hi]) if lo < hi else 0.0
            value = random.uniform(lo, hi) * 0.5 if hi - lo >= 2 * math.pi - 1e-3 else value
            target = bone.location if f["kind"] == "SLIDE" else bone.rotation_euler
            target[axis] = value * f["turn"][axis]
    bpy.context.view_layer.update()
    beyond.append({
        "values": convert.clean(build.stance_read(arm, built)),
        "frames": {b.name: flat(build.C4.inverted() @ (arm.matrix_world @ b.matrix)) for b in arm.pose.bones},
    })
check(design, {"poses": beyond, "samples": []})

kinds = ["CONSTANT", "LINEAR", "BEZIER", "BACK", "BOUNCE", "CIRC", "CUBIC", "ELASTIC", "EXPO", "QUAD", "QUART", "QUINT", "SINE"]
clip = {"name": "every", "fps": 24.0, "fps_base": 1.0, "range": [1, 1 + 10 * len(kinds)], "curves": [], "keys": []}
movable = sorted({(name, component) for name, component, _ in convert.value_slots(built["frames"]).values()})[:4]
for (joint, component), easing in zip(movable, ["AUTO", "IN", "OUT", "IN_OUT"]):
    clip["curves"].append({"joint": joint, "component": component, "first": len(clip["keys"]), "count": len(kinds) + 1, "extrapolation": "LINEAR",
                           "smoothing": "NONE", "before": "REPEAT_OFFSET", "after": "MIRROR", "before_cycles": 0, "after_cycles": 3})
    for i, k in enumerate(kinds + ["LINEAR"]):
        clip["keys"].append({"frame": 1 + 10 * i, "value": random.uniform(-0.5, 0.5), "left": [1 + 10 * i - 3, 0], "right": [1 + 10 * i + 3, 0],
                             "interpolation": k, "easing": easing, "back": 1.7, "amplitude": 0.2, "period": 5.0,
                             "handles": ["FREE", "FREE"], "kind": "KEYFRAME"})
imported = anim.import_clip(clip, scene)
exported = convert.clean(anim.export_clip(imported, scene, convert.value_slots(built["frames"])))
for a, b in zip(exported["curves"], convert.clean(clip["curves"])):
    assert a == b, (a, b)
for a, b in zip(exported["keys"], convert.clean(clip["keys"])):
    assert a == b, {k: (a[k], b[k]) for k in a if a[k] != b[k]}
assert exported["curves"] == convert.clean(clip["curves"]) and exported["keys"] == convert.clean(clip["keys"]), "a clip imports and exports as it was"
with open(design) as f:
    model = json.load(f)
model["clips"] = [exported]
with open(design, "w") as f:
    json.dump(model, f)
curves = anim.fcurves(imported)
samples = [{"clip": 0, "curve": i, "frame": t, "value": fc.evaluate(t)} for i, c in enumerate(exported["curves"]) for fc in curves if fc.data_path.endswith(convert.component_to_path(c["component"])[0]) and fc.array_index == convert.component_to_path(c["component"])[1] and c["joint"] in fc.data_path for t in [-40, -7.3, 0, 1, 5.5, 33.3, 70, 90.1, 150, 160.5, 190]]
check(design, {"poses": [], "samples": samples})

first, second = os.path.join(work, "a.mech"), os.path.join(work, "b.mech")
io_mech.write(scene, first, built)
io_mech.read(scene, first)
io_mech.write(scene, second, built)
with open(first) as a, open(second) as b:
    one, two = a.read().splitlines(), b.read().splitlines()
    diff = [(i, x, y) for i, (x, y) in enumerate(zip(one, two)) if x != y]
    assert len(one) == len(two) and not diff, ("a file read and written again is the same file", len(one), len(two), diff[:5], one[diff[0][0] - 3:diff[0][0] + 1] if diff else "")

imported = bpy.data.actions["every"]
anim.fcurves(imported)[0].modifiers.new("NOISE")
try:
    anim.export_clip(imported, scene, convert.value_slots(built["frames"]))
    raise AssertionError("a Noise modifier must refuse the export")
except anim.ExportError:
    pass

io_mech.clear(scene)
bpy.ops.mech.part_add(name="body")
bpy.ops.mech.shape_add(unit="BOX")
bpy.context.scene.cursor.location = (1, 0, 0)
bpy.ops.mech.slot_add()
slot = bpy.data.objects["body.slot"]
slot.mjolnir_slot.name, slot.mjolnir_slot.mirror = "arm", "X"
slot.rotation_euler = (0, 1.5707963, 0)
bpy.ops.mech.part_add(name="arm")
bpy.ops.mech.joint_add(kind="HINGE")
joint = bpy.data.collections["arm"].mjolnir_part.joints[0]
joint.name, joint.min, joint.max = "bend", (-1, 0, 0), (1, 0, 0)
bpy.ops.mech.shape_add(unit="CYLINDER")
for name, part, parent, at in [("body", "body", "", ""), ("arm", "arm", "body", "arm")]:
    bpy.ops.mech.instance_add()
    item = scene.mjolnir_assembly[-1]
    item.name, item.part, item.parent, item.slot = name, part, parent, at
arm = build.build(bpy.context)
names = {b.name for b in arm.pose.bones}
assert {"l_arm.bend", "r_arm.bend"} <= names, names
bpy.ops.mech.stance_set()
scratch = os.path.join(work, "scratch.mech")
io_mech.write(scene, scratch)
done = subprocess.run([os.path.abspath(cli), "build", scratch], capture_output=True, text=True)
assert done.returncode == 0 and "l_arm.bend" in done.stdout, done.stderr
print("mech add-on: all checks passed")
