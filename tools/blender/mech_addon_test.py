"""The add-on's behaviour, run inside Blender: `make mech-addon-test`. Each test is the workflow it names."""
import importlib.util
import json
import os
import random
import subprocess
import sys
import tempfile

import bpy
import mathutils

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "tools", "blender"))
MECH = os.path.join(ROOT, "bin", "mech")

import mjolnir_mech
from mjolnir_mech import anim, convert, hardware, pieces

mjolnir_mech.register()
CTX = bpy.context

ROTATE_X, ROTATE_Y, ROTATE_Z = 1, 2, 4


CREATURE = {
    "pieces": [
        {"name": "body", "parent": -1, "pose": [0, 0, 0, 0, 1, 0], "free": 63, "unit": "BOX", "centre": [0, 0, 0], "size": [1, 0.6, 2]},
        {"name": "thigh", "parent": 0, "rest_at": [0.2, -0.3, 0.4], "rest_turn": [0.1, 0.2, 0.3], "order": "XZY", "pose": [0.3, -0.2, 0, 0, 0, 0], "free": ROTATE_X,
         "lo": [-1, 0, 0, 0, 0, 0], "hi": [1, 0, 0, 0, 0, 0], "unit": "BOX", "centre": [0, -0.4, 0], "size": [0.2, 0.8, 0.2]},
        {"name": "shin", "parent": 1, "rest_at": [0, -0.8, 0], "order": "YXZ", "pose": [0, 0.4, 0, 0, 0, 0], "free": ROTATE_Y,
         "unit": "CYLINDER", "material": "steel", "centre": [0, -0.3, 0], "size": [0.15, 0.6, 0.15]},
    ],
    "clips": [{
        "name": "thigh.swing", "fps": 24, "fps_base": 1, "range": [1, 25],
        "curves": [{"piece": "shin", "axis": "ROTATE_Y", "first": 0, "count": 2},
                   {"piece": "thigh", "axis": "ROTATE_X", "first": 2, "count": 2, "extrapolation": "LINEAR"}],
        "keys": [{"frame": 1, "value": 0.0, "left": [-2, 0.0], "right": [4, 0.3]},
                 {"frame": 25, "value": 0.3, "left": [20, 0.3], "right": [30, 0.3]},
                 {"frame": 1, "value": -0.5, "left": [-1, -0.5], "right": [3, -0.5], "interpolation": "LINEAR"},
                 {"frame": 25, "value": 0.5, "left": [21, 0.5], "right": [29, 0.5], "interpolation": "LINEAR"}],
    }],
}


def fresh(data=CREATURE):
    pieces.read(CTX, data)
    return pieces.objects(CTX.scene)


def close(a, b, path=""):
    if isinstance(a, dict):
        assert set(a) == set(b), f"{path}: {sorted(a)} against {sorted(b)}"
        for k in a:
            close(a[k], b[k], f"{path}.{k}")
    elif isinstance(a, list):
        assert len(a) == len(b), f"{path}: {len(a)} against {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            close(x, y, f"{path}[{i}]")
    elif isinstance(a, float) or isinstance(b, float):
        assert abs(a - b) < 1e-5, f"{path}: {a} against {b}"
    else:
        assert a == b, f"{path}: {a} against {b}"


def test_a_mech_is_an_object_tree_and_never_an_armature():
    objs = fresh()
    assert [o.name for o in objs] == ["body", "thigh", "shin"]
    assert [o.parent.name for o in objs] == [pieces.ANCHOR, "body", "thigh"]
    assert not [o for o in bpy.data.objects if o.type == "ARMATURE"] and not bpy.data.armatures
    assert importlib.util.find_spec("mjolnir_mech.cli") is None, "nothing in the add-on runs the engine's tool"


def test_export_returns_what_import_read():
    fresh()
    close(pieces.write(CTX), convert.lean(convert.clean(convert.full(CREATURE))))


def turn_matrix(angles):
    """A rest turn as its rotation: the angles of a quarter turn about y are not unique."""
    return [round(v, 4) + 0.0 for row in mathutils.Euler(angles, "XYZ").to_matrix() for v in row]


def test_every_example_puppet_round_trips():
    for name in ("mech/humanoid", "mech/quadruped", "mech/spider", "mech/winged", "dragon/dragon", "tiger/tiger", "hexapod/hexapod", "hexapod/octopod", "hexapod/quadrupod", "atlas/atlas", "phoenix/phoenix"):
        folder, name = name.split("/")
        with open(os.path.join(ROOT, "examples", "creative", folder, "assets", f"{name}.mech")) as f:
            data = json.load(f)
        pieces.read(CTX, data)
        want, got = convert.lean(convert.clean(convert.full(data))), pieces.write(CTX)
        assert len(want["pieces"]) == len(got["pieces"])
        for side in (want, got):
            names = [p["name"] for p in side["pieces"]]
            side["pieces"] = {p["name"]: {**p, "parent": names[p.get("parent", 0)] if p.get("parent", 0) >= 0 else None, "rest_turn": turn_matrix(p.get("rest_turn", [0.0, 0.0, 0.0]))} for p in side["pieces"]}
        close(got["pieces"], want["pieces"])


def test_drivers_pass_through_an_import_and_export():
    data = {**CREATURE, "drivers": [{"piece": "shin", "axis": "ROTATE_Y", "expression": "yaw * 2", "vars": [{"name": "yaw", "piece": "thigh", "axis": "ROTATE_X"}]}]}
    pieces.read(CTX, data)
    close(pieces.write(CTX)["drivers"], data["drivers"])


def test_freedom_is_what_the_object_leaves_unlocked():
    body, thigh, shin = fresh()
    assert list(thigh.lock_rotation) == [False, True, True] and list(thigh.lock_location) == [True] * 3, "a hinge turns one axis"
    assert list(shin.lock_rotation) == [True, True, False], "engine y is Blender z"
    assert not any(body.lock_rotation) and not any(body.lock_location), "the body is free on every axis"
    assert pieces.write(CTX)["pieces"][1]["free"] == ROTATE_X
    limit = [c for c in thigh.constraints if c.type == "LIMIT_ROTATION"]
    assert len(limit) == 1 and limit[0].use_limit_x and (limit[0].min_x, limit[0].max_x) == (-1, 1)


def test_unlocking_an_axis_frees_it_in_the_file():
    body, thigh, _ = fresh()
    thigh.lock_rotation = [False, False, False]
    assert pieces.write(CTX)["pieces"][1]["free"] == 7, "all three turns are a ball"
    body.lock_rotation, body.lock_location = [True] * 3, [True] * 3
    assert "free" not in pieces.write(CTX)["pieces"][0], "locked on every axis is a weld"


def test_a_material_is_its_name_in_the_file():
    fresh()
    assert bpy.data.objects["shin"].active_material.name == "steel"
    assert pieces.write(CTX)["pieces"][2]["material"] == "steel"
    assert "material" not in pieces.write(CTX)["pieces"][1]


def test_a_key_on_a_locked_axis_refuses_the_export():
    fresh()
    shin = bpy.data.objects["shin"]
    action = bpy.data.actions.new(anim.action_name("bad", "shin"))
    fc = anim.new_fcurve(action, "rotation_euler", 0, "shin")
    fc.keyframe_points.insert(1, 0.5)
    try:
        pieces.write(CTX)
    except anim.ExportError as e:
        assert "locked" in str(e)
    else:
        raise AssertionError("exported a key on a locked axis")
    bpy.data.actions.remove(action)
    assert shin


def test_mate_size_changes_nothing_that_moves():
    objs = fresh()
    before = pieces.write(CTX)
    for o in objs:
        o.mech_mate.base, o.mech_mate.padding = 0.3, 0.02
    after = pieces.write(CTX)
    for a, b in zip(before["pieces"], after["pieces"]):
        for k in a:
            if k != "mate":
                assert a.get(k) == b.get(k), k


def test_a_part_is_what_is_welded_together():
    objs = fresh()
    body, thigh, shin = objs
    parts = pieces.parts(objs)
    close(parts.look["thigh"][1], [0.2, 0.8, 0.2])
    shin.lock_rotation = [True] * 3
    assert pieces.parts(objs).head["shin"] == "thigh", "a shin with nothing unlocked is welded to the thigh"


def test_blender_and_the_engine_place_every_piece_alike():
    """The strongest test: pose the objects in Blender, give the engine the same values, and compare every piece's frame."""
    objs = fresh()
    rng = random.Random(7)
    for o in objs:
        for i in range(3):
            if not o.lock_rotation[i]:
                o.rotation_euler[i] = rng.uniform(-0.8, 0.8)
            if not o.lock_location[i]:
                o.location[i] = rng.uniform(-0.2, 0.2)
    CTX.view_layer.update()
    data = convert.full(pieces.write(CTX))
    values, placed = [], {}
    for p, o in zip(data["pieces"], objs):
        values += [{"piece": p["name"], "axis": convert.AXES[a], "value": v} for a, v in enumerate(p["pose"]) if v]
        placed[p["name"]] = convert.flat(convert.engine_frame(o.matrix_world))
    with tempfile.TemporaryDirectory() as tmp:
        mech, probe = os.path.join(tmp, "creature.mech"), os.path.join(tmp, "probe.json")
        pieces.save(CTX, mech)
        with open(probe, "w") as f:
            json.dump({"poses": [{"values": values, "pieces": placed}]}, f)
        run = subprocess.run([MECH, "check", mech, probe], capture_output=True, text=True)
    assert run.stdout, run.stderr
    report = json.loads(run.stdout)
    assert report["piece_error"] < 1e-4, f"{report['worst']} is {report['piece_error']} off: {run.stdout}"


def test_a_clip_is_the_actions_of_the_objects_it_moves():
    fresh()
    action = bpy.data.actions["thigh.swing|thigh"]
    assert [fc.data_path for fc in anim.fcurves(action)] == ["rotation_euler"]
    pieces.play(CTX, "thigh.swing")
    assert bpy.data.objects["thigh"].animation_data.action == action and not bpy.data.objects["body"].animation_data, "only the objects it moves take it"
    close(pieces.write(CTX)["clips"], convert.lean(convert.clean(convert.full(CREATURE)))["clips"])


def test_every_curve_evaluates_in_the_engine_as_it_does_in_blender():
    fresh()
    samples = []
    for k, (piece, prop, index, sign) in enumerate([("shin", "rotation_euler", 2, 1), ("thigh", "rotation_euler", 0, 1)]):
        fc = next(f for f in anim.fcurves(bpy.data.actions[f"thigh.swing|{piece}"]) if (f.data_path, f.array_index) == (prop, index))
        samples += [{"clip": 0, "curve": k, "frame": frame, "value": sign * fc.evaluate(frame)} for frame in (1, 4.5, 10, 18.25, 25, 30)]
    with tempfile.TemporaryDirectory() as tmp:
        mech, probe = os.path.join(tmp, "creature.mech"), os.path.join(tmp, "probe.json")
        pieces.save(CTX, mech)
        with open(probe, "w") as f:
            json.dump({"samples": samples}, f)
        run = subprocess.run([MECH, "check", mech, probe], capture_output=True, text=True)
    assert json.loads(run.stdout)["curve_error"] < 1e-4, run.stdout


def test_the_hardware_preview_is_where_the_engine_builds_it():
    """Every box of the preview is centred on a node the engine builds, for the creature and the example creatures."""
    sources = [CREATURE]
    for name in ("mech/humanoid", "tiger/tiger", "hexapod/hexapod", "atlas/atlas", "phoenix/phoenix"):
        folder, name = name.split("/")
        with open(os.path.join(ROOT, "examples", "creative", folder, "assets", f"{name}.mech")) as f:
            sources.append(json.load(f))
    total = 0
    for data in sources:
        objs = fresh(data)
        CTX.view_layer.update()
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "creature.mech")
            pieces.save(CTX, path)
            nodes = json.loads(subprocess.run([MECH, "nodes", path], capture_output=True, text=True, check=True).stdout)
        centres = [mathutils.Vector(convert.blender_vector(n["at"])) for n in nodes]
        parts = pieces.parts(objs)
        boxes = [box for o in objs for box in hardware.boxes(o, objs, parts)]
        total += len(boxes)
        for box in boxes:
            centre = sum(box, mathutils.Vector()) / 8
            assert any((centre - c).length < 1e-3 for c in centres), f"a preview box at {tuple(centre)} has no node of the engine"
    assert total > 100, "the examples have hardware to preview"


def test_a_root_piece_stands_where_its_rest_puts_it():
    with open(os.path.join(ROOT, "examples", "creative", "mech", "assets", "humanoid.mech")) as f:
        data = convert.full(json.load(f))
    objs = fresh(data)
    CTX.view_layer.update()
    root = next(o for o, p in zip(objs, data["pieces"]) if p["parent"] < 0)
    want = mathutils.Vector(convert.blender_vector(data["pieces"][0]["rest_at"]))
    assert want.length > 0.5 and (root.matrix_world.translation - want).length < 1e-4
    assert pieces.write(CTX)["pieces"][0].get("parent", -1) == -1


TESTS = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]


def main():
    failed = 0
    for t in TESTS:
        try:
            t()
            print("ok  ", t.__name__)
        except Exception as e:
            failed += 1
            print("FAIL", t.__name__, "-", e)
    sys.exit(1 if failed else 0)


main()
