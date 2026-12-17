"""The add-on against the engine, headless:

    blender -b --python tools/blender/test_roundtrip.py -- bin/mech examples/creative/tiger/assets/tiger.mech

The armature a rig reads into must place every bone as the engine does at any pose, inside the stops and past them, with
its drivers and clips; every F-curve must evaluate in the engine as it does in Blender; a rig read and written again must
come out the same; and the operators must put joints, parts and couplings into the rig as the engine reads them.
"""
import json
import math
import os
import random
import subprocess
import sys
import tempfile

import bpy
import mathutils

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mjolnir_mech
from mjolnir_mech import anim, convert, parts, prefab, rig_io, units

cli, source = sys.argv[sys.argv.index("--") + 1:][:2]
work = tempfile.mkdtemp(prefix="mechtest")

mjolnir_mech.register()
os.environ["MECH_CLI"] = os.path.abspath(cli)
context = bpy.context
scene = context.scene
TOLERANCE = 1e-5


def run(*args):
    return subprocess.run([os.path.abspath(cli), *args], capture_output=True, text=True)


def check(rig, probe):
    path, probed = os.path.join(work, "rig.mech"), os.path.join(work, "probe.json")
    for p, value in ((path, rig), (probed, probe)):
        with open(p, "w") as f:
            json.dump(value, f)
    done = run("check", path, probed)
    assert done.returncode == 0, done.stdout + done.stderr
    return json.loads(done.stdout)


def same(a, b, where="rig"):
    """Where a and b differ, floats to TOLERANCE; None where they do not."""
    if isinstance(a, float) or isinstance(b, float):
        return None if abs(a - b) <= TOLERANCE else f"{where}: {a} != {b}"
    if isinstance(a, dict):
        if a.keys() != b.keys():
            return f"{where}: keys {sorted(a)} != {sorted(b)}"
        return next((d for k in a if (d := same(a[k], b[k], f"{where}.{k}"))), None)
    if isinstance(a, list):
        if len(a) != len(b):
            return f"{where}: {len(a)} items != {len(b)}"
        return next((d for i, (x, y) in enumerate(zip(a, b)) if (d := same(x, y, f"{where}[{i}]"))), None)
    return None if a == b else f"{where}: {a!r} != {b!r}"


def as_played(key):
    """A key as it plays: the parameters its interpolation does not read are no part of it."""
    return {k: v for k, v in key.items() if k not in ("back", "amplitude", "period") or k in anim.EASE_PARAMS.get(key["interpolation"], [])}


def canonical(rig):
    """The rig by names, as it means: bones, channels and drivers known by what they move, not by where they are listed."""
    bones = [b["name"] for b in rig["bones"]]
    named = [f'{bones[c["bone"]]} {c["axis"]}' for c in rig["channels"]]
    return {
        "bones": {b["name"]: {"parent": bones[b["parent"]] if b["parent"] >= 0 else "", "rest": b["rest"]} for b in rig["bones"]},
        "nodes": [{**n, "bone": bones[n["bone"]]} for n in rig["nodes"]],
        "channels": {named[i]: {k: c[k] for k in ("lo", "hi", "base")} for i, c in enumerate(rig["channels"])},
        "drivers": {named[d["channel"]]: {"expression": d["expression"], "vars": [{"name": v["name"], "channel": named[v["channel"]]} for v in d["vars"]]}
                    for d in rig["drivers"]},
        "clips": {c["name"]: {**{k: c[k] for k in ("fps", "fps_base", "range")}, "curves": {
            f'{u["bone"]} {u["axis"]}': {**{k: v for k, v in u.items() if k not in ("first", "count")}, "keys": [as_played(k) for k in c["keys"][u["first"]:u["first"] + u["count"]]]}
            for u in c["curves"]}} for c in rig["clips"]},
    }


def bones_now(arm):
    context.view_layer.update()
    return {b.name: convert.flat(convert.C4.inverted() @ arm.matrix_world @ b.matrix) for b in arm.pose.bones}


def pose(arm, rig, value):
    """Set every channel of the armature to value(channel), and say so as a probe's settings."""
    settings = []
    for c in rig["channels"]:
        bone = rig["bones"][c["bone"]]["name"]
        prop, index = convert.axis_path(c["axis"])
        v = value(c)
        getattr(arm.pose.bones[bone], prop)[index] = v
        settings.append({"bone": bone, "axis": c["axis"], "value": v})
    return settings


rig = rig_io.parse(source)
driven = {d["channel"] for d in rig["drivers"]}
free = next(i for i, c in enumerate(rig["channels"]) if i not in driven and c["axis"].startswith("ROTATE"))
rig["drivers"].append({"channel": free, "expression": "sin(frame * 0.1) * 0.3", "vars": []})

arm = rig_io.read(context, rig)
assert len(arm.pose.bones) == len(rig["bones"]) and len(rig_io.nodes(arm)) == len(rig["nodes"])
written = rig_io.write(context)
assert not (d := same(canonical(written), canonical(convert.clean(rig)))), ("a rig reads into Blender and writes as it was", d)
rig_io.read(context, written)
again = rig_io.write(context)
assert not (d := same(again, written)), ("a rig read and written again is the same rig", d)
arm = rig_io.read(context, rig)

random.seed(1)


def inside(c):
    return random.uniform(c["lo"], c["hi"]) if c["lo"] < c["hi"] else random.uniform(-1, 1)


def past(c):
    return random.choice([c["lo"] - 0.3, c["hi"] + 0.3, c["lo"], c["hi"]]) if c["lo"] < c["hi"] < c["lo"] + math.pi else inside(c)


poses = []
for frame, value in [(1, inside), (7, inside), (13, inside), (3, past), (21, past)]:
    scene.frame_set(frame)
    settings = pose(arm, rig, value)
    poses.append({"values": settings, "clip": "", "seconds": 0.0, "frame": frame, "bones": bones_now(arm)})
checked = check(rig, {"poses": poses, "samples": []})
assert checked["bone_error"] <= TOLERANCE, ("Blender places every bone as the engine does, its stops and drivers too", checked)

rig_io.show_base(arm)
played = []
for clip in rig["clips"]:
    anim.assign(arm, bpy.data.actions[clip["name"]])
    start, end = clip["range"]
    for frame in sorted({int(start), int(start) + 1, int((start + end) / 2), int(end) - 2, int(end)}):
        scene.frame_set(frame)
        seconds = (frame - start) * clip["fps_base"] / clip["fps"]
        played.append({"values": [], "clip": clip["name"], "seconds": seconds, "frame": frame, "bones": bones_now(arm)})
    arm.animation_data.action = None
    rig_io.show_base(arm)
checked = check(rig, {"poses": played, "samples": []})
assert checked["bone_error"] <= TOLERANCE, ("a clip plays in Blender as it does in the engine", checked)

kinds = ["CONSTANT", "LINEAR", "BEZIER", "BACK", "BOUNCE", "CIRC", "CUBIC", "ELASTIC", "EXPO", "QUAD", "QUART", "QUINT", "SINE"]
every = {"name": "every", "fps": 24.0, "fps_base": 1.0, "range": [1, 1 + 10 * len(kinds)], "curves": [], "keys": []}
channels = {(rig["bones"][c["bone"]]["name"], c["axis"]) for c in rig["channels"]}
for (bone, axis), easing in zip(sorted(channels)[:4], ["AUTO", "IN", "OUT", "IN_OUT"]):
    every["curves"].append({"bone": bone, "axis": axis, "first": len(every["keys"]), "count": len(kinds) + 1, "extrapolation": "LINEAR",
                            "smoothing": "NONE", "before": "REPEAT_OFFSET", "after": "MIRROR", "before_cycles": 0, "after_cycles": 3})
    for i, k in enumerate(kinds + ["LINEAR"]):
        every["keys"].append({"frame": 1 + 10 * i, "value": random.uniform(-0.5, 0.5), "left": [1 + 10 * i - 3, 0], "right": [1 + 10 * i + 3, 0],
                              "interpolation": k, "easing": easing, "back": 1.7, "amplitude": 0.2, "period": 5.0,
                              "handles": ["FREE", "FREE"], "kind": "KEYFRAME"})
action = anim.import_clip(every, scene)
exported = anim.export_clip(action, scene, channels)
filled = convert.full(exported, "clips")
assert not (d := same(convert.clean({**filled, "keys": [as_played(k) for k in filled["keys"]]}), convert.clean({**every, "keys": [as_played(k) for k in every["keys"]]}))), ("a clip imports and exports as it was", d)
by_target = {(c["bone"], c["axis"]): i for i, c in enumerate(exported["curves"])}
samples = [{"clip": len(rig["clips"]), "curve": by_target[(m.group(1), convert.path_axis(m.group(2), fc.array_index))], "frame": t, "value": fc.evaluate(t)}
           for fc in anim.fcurves(action) if (m := anim.PATH.match(fc.data_path)) for t in [-40, -7.3, 0, 1, 5.5, 33.3, 70, 90.1, 150, 160.5, 190]]
checked = check({**rig, "clips": rig["clips"] + [exported]}, {"poses": [], "samples": samples})
assert checked["curve_error"] <= TOLERANCE, ("every F-curve evaluates in the engine as in Blender", checked)


def refused(change, undo, word):
    change()
    try:
        rig_io.write(context)
        raise AssertionError(f"{word} must refuse the export")
    except (anim.ExportError, rig_io.RigError) as e:
        assert word in str(e), (word, str(e))
    undo()
    rig_io.write(context)


fc = anim.fcurves(action)[0]
refused(lambda: fc.modifiers.new("NOISE"), lambda: fc.modifiers.remove(fc.modifiers[-1]), "NOISE")
bpy.data.actions.remove(action)
first = arm.pose.bones[rig["bones"][rig["channels"][0]["bone"]]["name"]]
refused(lambda: first.constraints.new("IK"), lambda: first.constraints.remove(first.constraints[-1]), "IK")


def scaling():
    anim.new_fcurve(bpy.data.actions.new("scaling"), f'pose.bones["{first.name}"].scale', 0, "scale").keyframe_points.insert(1, 2.0)


refused(scaling, lambda: bpy.data.actions.remove(bpy.data.actions["scaling"]), "scale")
held = arm.pose.bones[rig["bones"][0]["name"]]
refused(lambda: setattr(held, "lock_rotation", (False, True, True)) or setattr(held, "rotation_mode", "XYZ"),
        lambda: setattr(held, "lock_rotation", (True, True, True)) or setattr(held, "rotation_mode", "ZYX"), "XYZ")


def python_driver():
    d = arm.driver_add(f'pose.bones["{first.name}"].location', 2).driver
    d.type, d.expression = "SCRIPTED", "__import__('os').getpid()"


refused(python_driver, lambda: arm.driver_remove(f'pose.bones["{first.name}"].location', 2), "simple expression")

I = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
down = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, -0.5, 0, 1.0]
chain = {"bones": [{"name": "root", "parent": -1, "rest": I}] + [{"name": f"tail{k}", "parent": k, "rest": down} for k in range(4)],
         "nodes": [{"bone": k, "unit": "BOX", "param": 0.0, "glow": 0.0, "local": I} for k in range(1, 5)],
         "channels": [{"bone": k, "axis": "ROTATE_Z", "lo": -1.0, "hi": 1.0, "base": 0.0} for k in range(1, 5)], "drivers": [], "clips": []}
prefab.coupling(chain, [1, 2, 3, 4], "ROTATE_Z", "tail", "RAMP")
arm = rig_io.read(context, chain)
arm.pose.bones["tail.bend"].rotation_euler[0] = 0.2
context.view_layer.update()
turned = [arm.pose.bones[f"tail{k}"].rotation_euler[2] for k in range(4)]
assert all(a < b for a, b in zip(turned, turned[1:])) and turned[0] > 0, ("a ramp turns each bone of the chain more than the one before", turned)
bent = {"values": [{"bone": "tail.bend", "axis": "ROTATE_X", "value": 0.2}], "clip": "", "seconds": 0, "frame": 0, "bones": bones_now(arm)}
checked = check(chain, {"poses": [bent], "samples": []})
assert checked["bone_error"] <= TOLERANCE, ("turning the control bone bends the chain in the engine as in Blender", checked)

arm.data.bones.active = arm.data.bones["tail1"]
scene.cursor.matrix = arm.matrix_world @ arm.data.bones["tail1"].matrix_local @ mathutils.Matrix.Translation((0, -0.5, 0))
assert bpy.ops.mech.joint_add(name="knee", kind="HINGE", lo=(-1, 0, 0), hi=(1, 0, 0), size=0.3) == {"FINISHED"}
made = rig_io.write(context)
names = [b["name"] for b in made["bones"]]
knee = names.index("knee")
assert made["bones"][knee]["parent"] == names.index("tail1"), "a joint hangs from the active bone"
assert [c["axis"] for c in made["channels"] if c["bone"] == knee] == ["ROTATE_X"], "a hinge turns about its bone's x"
assert any(n["bone"] == knee for n in made["nodes"]), "a joint with a size is dressed in hardware"
jointed = os.path.join(work, "jointed.mech")
rig_io.save(context, jointed)
blocked = [p for p in json.loads(run("check", jointed).stdout)["problems"] if p["bone"] == "knee" and p["fault"] == "BLOCKED"]
assert not blocked, ("a joint the engine's rules make clears its stops", blocked)

plans = os.path.join(os.path.dirname(mjolnir_mech.__file__), "plans")

for unit in units.UNITS:
    for param in (0.0, 0.5, 1.0):
        zs = [v.co.z for v in units.unit_mesh(unit, param).vertices]
        assert abs(min(zs)) < TOLERANCE and max(zs) > 0, ("a unit stands on its origin, +Z out", unit, param)

arm = rig_io.armature(scene)
arm.data.bones.active = arm.data.bones["tail3"]
bones_before, nodes_before = len(arm.data.bones), len(rig_io.nodes(arm))
under = parts.subtree(arm, "tail3")
assert bpy.ops.mech.part_make("EXEC_DEFAULT", name="grab") == {"FINISHED"}
part = bpy.data.objects["grab"]
assert part.users_collection[0].asset_data is not None, "a part is an asset"
assert len(part.data.bones) == len(under) and len(parts.nodes_on(part, set(under))) == len(parts.nodes_on(arm, set(under))), "a part holds its bone's subtree and the nodes riding it"
bpy.ops.object.select_all(action="DESELECT")
part.select_set(True)
assert bpy.ops.mech.bolt() == {"FINISHED"}
arm = rig_io.armature(scene)
assert len(arm.data.bones) == bones_before + len(under) and len(rig_io.nodes(arm)) == nodes_before + len(parts.nodes_on(arm, {f"grab.{n}" for n in under})), "a bolted part adds its bones and nodes"
context.view_layer.update()
for n in under:
    was, now = arm.matrix_world @ arm.pose.bones[n].matrix, arm.matrix_world @ arm.pose.bones[f"grab.{n}"].matrix
    assert max(abs(a - b) for r, q in zip(was, now) for a, b in zip(r, q)) < TOLERANCE, ("a bolted part stands where it was made", n)
bolted = rig_io.write(context)
assert sum(b["name"].startswith("grab.") for b in bolted["bones"]) == len(under), "a bolted part's bones are named under its name"

arm.data.bones["tail3"].name = "tail3.L"
bpy.ops.object.mode_set(mode="EDIT")
twin = arm.data.edit_bones.new("tail3.R")
twin.head, twin.tail = (1, 0, 0), (1, 0.2, 0)
bpy.ops.object.mode_set(mode="OBJECT")
reflect = arm.matrix_world @ mathutils.Matrix.Diagonal((-1, 1, 1, 1)) @ arm.matrix_world.inverted()
cloud = lambda bone, plane: sorted(tuple(round(c, 3) for c in plane @ o.matrix_world @ v.co) for o in parts.nodes_on(arm, {bone}) for v in o.data.vertices)
assert bpy.ops.mech.nodes_mirror() == {"FINISHED"}
context.view_layer.update()
assert parts.nodes_on(arm, {"tail3.R"}) and cloud("tail3.R", mathutils.Matrix.Identity(4)) == cloud("tail3.L", reflect), "mirroring nodes gives a bone's mirror the reflection of its nodes"
for o in parts.nodes_on(arm, {"tail3.R"}):
    bpy.data.objects.remove(o)
bpy.ops.object.mode_set(mode="EDIT")
arm.data.edit_bones.remove(arm.data.edit_bones["tail3.R"])
bpy.ops.object.mode_set(mode="OBJECT")
arm.data.bones["tail3.L"].name = "tail3"

arm = rig_io.armature(scene)
arm.data.bones.active = arm.data.bones["tail2"]
bpy.ops.mech.nodes_edit()
ghosted = [o for o in rig_io.nodes(arm) if o.parent_bone != "tail2"]
assert ghosted and all(o.display_type == "WIRE" and o.hide_select for o in ghosted), "editing a bone's nodes ghosts the others"
bpy.ops.mech.nodes_all()
assert all(o.display_type != "WIRE" for o in rig_io.nodes(arm)), "editing all nodes draws them solid again"
bpy.ops.mech.node_add(unit="SPHERE")
assert rig_io.write(context)["nodes"][-1]["unit"] == "SPHERE", "an added node rides the active bone as a unit of the engine"

for plan in sorted(n[:-5] for n in os.listdir(plans) if n.endswith(".mech")):
    bpy.ops.mech.plan_new(plan=plan)
    planned = rig_io.parse(os.path.join(plans, f"{plan}.mech"))
    with open(os.path.join(plans, f"{plan}.mech")) as f:
        assert convert.text(convert.lean(planned)) + "\n" == f.read(), f"the add-on writes the {plan} plan in the engine's own words"
    assert not (d := same(canonical(rig_io.write(context)), canonical(planned))), (f"the {plan} plan reads and writes as it is", d)
print("mech add-on: all checks passed")
