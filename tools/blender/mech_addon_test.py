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
from mjolnir_mech import anim, controls, convert, drivers, hardware, mechjoint, parts, pieces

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
    CTX.view_layer.update()
    return pieces.armature(CTX.scene)


def close(a, b, path="", tolerance=1e-5):
    if isinstance(a, dict):
        assert set(a) == set(b), f"{path}: {sorted(a)} against {sorted(b)}"
        for k in a:
            close(a[k], b[k], f"{path}.{k}", tolerance)
    elif isinstance(a, list):
        assert len(a) == len(b), f"{path}: {len(a)} against {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            close(x, y, f"{path}[{i}]", tolerance)
    elif isinstance(a, float) or isinstance(b, float):
        assert abs(a - b) < tolerance, f"{path}: {a} against {b}"
    else:
        assert a == b, f"{path}: {a} against {b}"


def test_a_mech_is_an_armature_with_a_bone_per_piece():
    arm = fresh()
    assert pieces.bones(arm) == ["body", "thigh", "shin"]
    assert [arm.data.bones[n].parent.name if arm.data.bones[n].parent else None for n in pieces.bones(arm)] == [None, "body", "thigh"]
    assert sorted(pieces.looks(arm)) == ["body", "shin", "thigh"] and all(o.parent_type == "BONE" for o in arm.children), "a look is the mesh on its bone"
    assert importlib.util.find_spec("mjolnir_mech.cli") is None, "nothing in the add-on runs the engine's tool"


def test_export_returns_what_import_read():
    fresh()
    close(pieces.write(CTX), convert.lean(convert.clean(convert.full(CREATURE))))


def turn_matrix(angles):
    """A rest turn as its rotation: the angles of a quarter turn about y are not unique."""
    return [v + 0.0 for row in mathutils.Euler(angles, "XYZ").to_matrix() for v in row]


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
        close(got["pieces"], want["pieces"], tolerance=1e-4)


def test_drivers_pass_through_an_import_and_export():
    data = {**CREATURE, "drivers": [{"piece": "shin", "axis": "ROTATE_Y", "expression": "yaw * 2", "vars": [{"name": "yaw", "piece": "thigh"}]}]}
    arm = fresh(data)
    close(pieces.write(CTX)["drivers"], data["drivers"])
    arm.pose.bones["thigh"].rotation_euler[0] = 0.3
    CTX.view_layer.update()
    assert abs(arm.pose.bones["shin"].rotation_euler[1] - 0.6) < 1e-6, "a driver is Blender's: the bone turns as its expression says"


def test_a_driver_the_engine_cannot_read_refuses_the_export():
    arm = fresh({**CREATURE, "drivers": [{"piece": "shin", "axis": "ROTATE_Y", "expression": "k", "vars": [{"name": "k", "piece": "thigh"}]}]})
    arm.pose.bones["thigh"]["k"] = 1.0
    var = arm.animation_data.drivers[0].driver.variables[0]
    var.targets[0].data_path = 'pose.bones["thigh"]["k"]'
    try:
        pieces.write(CTX)
    except drivers.DriverError:
        return
    raise AssertionError("a variable that is not a bone channel was exported")


def test_freedom_is_what_the_bone_leaves_unlocked():
    arm = fresh()
    body, thigh, shin = (arm.pose.bones[n] for n in ("body", "thigh", "shin"))
    assert list(thigh.lock_rotation) == [False, True, True] and list(thigh.lock_location) == [True] * 3, "a hinge turns one axis"
    assert list(shin.lock_rotation) == [True, False, True], "a bone's axes are the piece's"
    assert not any(body.lock_rotation) and not any(body.lock_location), "the body is free on every axis"
    assert pieces.write(CTX)["pieces"][1]["free"] == ROTATE_X
    limit = [c for c in thigh.constraints if c.type == "LIMIT_ROTATION"]
    assert len(limit) == 1 and limit[0].use_limit_x and (limit[0].min_x, limit[0].max_x) == (-1, 1)
    assert thigh.use_ik_limit_x and (thigh.ik_min_x, thigh.ik_max_x) == (-1, 1) and thigh.lock_ik_y, "Blender's IK keeps to the stops too"


def test_unlocking_an_axis_frees_it_in_the_file():
    arm = fresh()
    thigh = arm.pose.bones["thigh"]
    thigh.lock_rotation = thigh.lock_ik_x, thigh.lock_ik_y, thigh.lock_ik_z = [False] * 3
    assert pieces.write(CTX)["pieces"][1]["free"] == 7, "all three turns are a ball"
    body = arm.pose.bones["body"]
    body.lock_rotation, body.lock_location = [True] * 3, [True] * 3
    assert "free" not in pieces.write(CTX)["pieces"][0], "locked on every axis is a weld"


def test_an_axis_the_ik_may_not_turn_is_not_free_and_an_ik_limit_is_a_stop():
    arm = fresh()
    thigh = arm.pose.bones["thigh"]
    thigh.lock_rotation = [False] * 3
    thigh.lock_ik_x, thigh.lock_ik_y, thigh.lock_ik_z = False, True, False
    thigh.use_ik_limit_z, thigh.ik_min_z, thigh.ik_max_z = True, -0.5, 0.25
    p = pieces.write(CTX)["pieces"][1]
    assert p["free"] == ROTATE_X | ROTATE_Z, "the IK-locked y turn is a weld"
    assert p["lo"][2] == -0.5 and p["hi"][2] == 0.25, "an IK limit stops the turn as a Limit Rotation does"


def test_ik_stiffness_is_the_pieces_per_axis_resistance_to_ik():
    arm = fresh()
    arm.pose.bones["thigh"].ik_stiffness_x = 0.75
    p = pieces.write(CTX)["pieces"][1]
    assert p["stiff"] == [0.75, 0, 0]
    assert "stiff" not in pieces.write(CTX)["pieces"][2], "a piece left loose omits it"


def test_a_material_is_its_name_in_the_file():
    fresh()
    assert bpy.data.objects["shin.look"].active_material.name == "steel"
    assert pieces.write(CTX)["pieces"][2]["material"] == "steel"
    assert "material" not in pieces.write(CTX)["pieces"][1]


def test_a_key_on_a_locked_axis_refuses_the_export():
    arm = fresh()
    action = bpy.data.actions.new("bad")
    action[anim.MARK] = True
    fc = anim.new_fcurve(action, anim.data_path("shin", "rotation_euler"), 0, "shin")
    fc.keyframe_points.insert(1, 0.5)
    try:
        pieces.write(CTX)
    except anim.ExportError as e:
        assert "locked" in str(e)
    else:
        raise AssertionError("exported a key on a locked axis")
    bpy.data.actions.remove(action)
    assert arm


def test_mate_size_changes_nothing_that_moves():
    arm = fresh()
    before = pieces.write(CTX)
    for b in arm.data.bones:
        b.mech_mate.size = "L"
    after = pieces.write(CTX)
    for a, b in zip(before["pieces"], after["pieces"]):
        for k in a:
            if k != "mate":
                assert a.get(k) == b.get(k), k
    assert all(p["mate"] == {"size": "L"} for p in after["pieces"])


def test_a_part_is_what_is_welded_together():
    fresh()
    ps = convert.full(pieces.write(CTX))["pieces"]
    close(parts.parts(ps).look["thigh"][1], [0.2, 0.8, 0.2])
    ps[2]["free"] = 0
    assert parts.parts(ps).head["shin"] == "thigh", "a shin with nothing unlocked is welded to the thigh"


def probe(mech, document):
    with tempfile.TemporaryDirectory() as tmp:
        path, probe_path = os.path.join(tmp, "creature.mech"), os.path.join(tmp, "probe.json")
        pieces.save(CTX, path)
        with open(probe_path, "w") as f:
            json.dump(document, f)
        run = subprocess.run([MECH, "check", path, probe_path], capture_output=True, text=True)
    assert run.stdout, run.stderr
    return json.loads(run.stdout)


def engine_matrix(pb):
    return convert.flat(convert.engine_world(pb.matrix))


def settings(arm):
    """The values the file's pieces are posed at, as the engine takes them."""
    out = []
    for p in convert.full(pieces.write(CTX))["pieces"]:
        out += [{"piece": p["name"], "axis": convert.AXES[a], "value": v} for a, v in enumerate(p["pose"]) if v]
    return out


def test_blender_and_the_engine_place_every_piece_alike():
    """The strongest test: pose the bones in Blender, give the engine the same values, and compare every piece's frame."""
    arm = fresh()
    rng = random.Random(7)
    for pb in arm.pose.bones:
        for i in range(3):
            if not pb.lock_rotation[i]:
                pb.rotation_euler[i] = rng.uniform(-0.8, 0.8)
            if not pb.lock_location[i]:
                pb.location[i] = rng.uniform(-0.2, 0.2)
    CTX.view_layer.update()
    report = probe(MECH, {"poses": [{"values": settings(arm), "pieces": {pb.name: engine_matrix(pb) for pb in arm.pose.bones}}]})
    assert report["piece_error"] < 1e-4, f"{report['worst']} is {report['piece_error']} off: {report}"


def test_a_clip_is_an_action_of_the_armature():
    arm = fresh()
    action = bpy.data.actions["thigh.swing"]
    assert sorted({fc.data_path for fc in anim.fcurves(action)}) == ['pose.bones["shin"].rotation_euler', 'pose.bones["thigh"].rotation_euler']
    pieces.play(CTX, "thigh.swing")
    assert arm.animation_data.action == action
    close(pieces.write(CTX)["clips"], convert.lean(convert.clean(convert.full(CREATURE)))["clips"])


def test_every_curve_evaluates_in_the_engine_as_it_does_in_blender():
    fresh()
    samples = []
    action = bpy.data.actions["thigh.swing"]
    for k, (piece, prop, index) in enumerate([("shin", "rotation_euler", 1), ("thigh", "rotation_euler", 0)]):
        fc = next(f for f in anim.fcurves(action) if (f.data_path, f.array_index) == (anim.data_path(piece, prop), index))
        samples += [{"clip": 0, "curve": k, "frame": frame, "value": fc.evaluate(frame)} for frame in (1, 4.5, 10, 18.25, 25, 30)]
    assert probe(MECH, {"samples": samples})["curve_error"] < 1e-4


def test_the_hardware_preview_is_where_the_engine_builds_it():
    """Every box of the preview is centred on a node the engine builds, for the creature and the example creatures."""
    sources = [CREATURE]
    for name in ("mech/humanoid", "tiger/tiger", "hexapod/hexapod", "atlas/atlas", "phoenix/phoenix"):
        folder, name = name.split("/")
        with open(os.path.join(ROOT, "examples", "creative", folder, "assets", f"{name}.mech")) as f:
            sources.append(json.load(f))
    total = 0
    for data in sources:
        arm = fresh(data)
        names = [p["name"] for p in pieces.pieces_of(arm)]
        steered = hardware.steered(convert.full({"pieces": pieces.pieces_of(arm)})["pieces"], convert.full({"controls": controls.write(arm, names)})["controls"])
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "creature.mech")
            pieces.save(CTX, path)
            for pb in arm.pose.bones:
                for c in pb.constraints:
                    c.mute = True
            for fc in arm.animation_data.drivers if arm.animation_data else []:
                fc.mute = True
            CTX.view_layer.update()
            nodes = json.loads(subprocess.run([MECH, "nodes", path], capture_output=True, text=True, check=True).stdout)
        centres = [convert.blender_world(mathutils.Matrix.Translation(n["at"])).translation for n in nodes]
        ps = convert.full({"pieces": pieces.pieces_of(arm)})["pieces"]
        pr = parts.parts(ps)
        boxes = [[arm.pose.bones[holder].matrix @ c for c in corners] for i in range(len(ps)) for holder, corners in hardware.boxes(ps, pr, i, steered)]
        total += len(boxes)
        for box in boxes:
            centre = sum(box, mathutils.Vector()) / 8
            assert any((centre - c).length < 1e-3 for c in centres), f"a preview box at {tuple(centre)} has no node of the engine"
    assert total > 100, "the examples have hardware to preview"


def test_the_joint_hardware_is_the_engines():
    """The port of mechjoint makes the shapes the engine's mechjoint makes, for every kind and size."""
    cases = [((0, -2, 0, 2, 2, 2), (0, 2, 0, 2, 2, 2)), ((0, -1.2, 0, 2, 1, 1), (0.1, 1, 0, 1, 1.4, 0.8)), ((0, -0.7, 0, 1, 0.8, 1), (0, 0.6, 0.3, 0.6, 1, 0.6)),
             ((0.3, -3, 0, 2, 4, 1.5), (0, 0.4, 0, 1, 0.6, 1)), ((1.5, -0.2, 0, 1, 1, 1), (-0.2, 1, 0, 1, 1, 1))]
    shapes = 0
    for kind in ("HINGE", "BALL", "TURNTABLE", "RAIL"):
        for size in ("L", "M", "S"):
            for parent, child in cases:
                for round_ in (0, 1):
                    text = lambda b: ",".join(map(str, (*b, round_)))
                    ran = subprocess.run([MECH, "joint", kind, size, text(parent), text(child)], capture_output=True, text=True, check=True)
                    theirs = json.loads(ran.stdout)
                    ours = mechjoint.joint_make(kind, size, mechjoint.Box(parent[:3], parent[3:], bool(round_)), mechjoint.Box(child[:3], child[3:], bool(round_)))
                    assert [(t["unit"], t["child"]) for t in theirs] == [(u, c) for u, _, c in ours], f"{kind} {size} {parent} {child}"
                    for t, (_, local, _) in zip(theirs, ours):
                        assert all(abs(t["local"][4 * r + c] - local[r][c]) < 1e-5 for r in range(4) for c in range(4)), f"{kind} {size} {parent} {child}"
                    shapes += len(ours)
    assert shapes > 200, "the cases have hardware to compare"


def test_a_root_piece_stands_where_its_rest_puts_it():
    with open(os.path.join(ROOT, "examples", "creative", "mech", "assets", "humanoid.mech")) as f:
        data = convert.full(json.load(f))
    arm = fresh(data)
    root = data["pieces"][0]
    want = convert.blender_world(mathutils.Matrix.Translation(root["rest_at"])).translation
    assert want.length > 0.5 and (arm.pose.bones[root["name"]].matrix.translation - want).length < 1e-4
    assert pieces.write(CTX)["pieces"][0].get("parent", -1) == -1


MOVE = 8 | 16 | 32

REACHING = {
    "pieces": [
        {"name": "base", "parent": -1},
        {"name": "upper", "parent": 0, "free": ROTATE_X, "lo": [-2, 0, 0, 0, 0, 0], "hi": [2, 0, 0, 0, 0, 0]},
        {"name": "lower", "parent": 1, "rest_at": [0, 1, 0], "free": ROTATE_X, "lo": [-2.5, 0, 0, 0, 0, 0], "hi": [2.5, 0, 0, 0, 0, 0]},
        {"name": "end", "parent": 2, "rest_at": [0, 1, 0]},
        {"name": "goal", "parent": 0, "free": MOVE},
        {"name": "turner", "parent": 0, "free": ROTATE_Z, "rest_at": [2, 0, 0]},
        {"name": "follower", "parent": 0, "free": 7, "rest_at": [3, 0, 0], "rest_turn": [0.2, 0, 0]},
        {"name": "aimer", "parent": 0, "free": 7, "rest_at": [-2, 0, 0], "rest_turn": [0, 0.3, 0]},
        {"name": "mark", "parent": 0, "free": MOVE},
        {"name": "anchor", "parent": 0, "rest_at": [0, 0, 3]},
        {"name": "slider", "parent": 0, "free": 8, "rest_at": [0, 0, 6]},
    ],
    "controls": [
        {"kind": "DAMPED_TRACK", "piece": "aimer", "target": "mark", "weight": 0.5},
        {"kind": "COPY_ROTATION", "piece": "follower", "target": "turner"},
        {"kind": "LIMIT_DISTANCE", "piece": "slider", "target": "anchor", "distance": 2},
        {"kind": "IK", "piece": "lower", "target": "goal", "chain": 2, "tip": [0, 1, 0]},
    ],
}

CHAINED = {
    "pieces": [
        {"name": "base", "parent": -1},
        {"name": "c0", "parent": 0, "free": 7},
        {"name": "c1", "parent": 1, "rest_at": [0, 1, 0], "free": 7},
        {"name": "c2", "parent": 2, "rest_at": [0, 1, 0], "free": 7},
        {"name": "end", "parent": 3, "rest_at": [0, 1, 0]},
        {"name": "h0", "parent": 0, "free": MOVE},
        {"name": "h1", "parent": 0, "free": MOVE, "rest_at": [0, 1, 0.3]},
        {"name": "h2", "parent": 0, "free": MOVE, "rest_at": [0, 2, 0.5]},
        {"name": "h3", "parent": 0, "free": MOVE, "rest_at": [0, 3, 0.3]},
    ],
    "controls": [{"kind": "SPLINE_IK", "piece": "c2", "handles": ["h0", "h1", "h2", "h3"], "chain": 3, "tip": [0, 1, 0]}],
}


def test_controls_are_the_constraints_of_the_bones():
    for data in (REACHING, CHAINED):
        arm = fresh(data)
        close(pieces.write(CTX)["controls"], convert.lean(convert.clean(convert.full(data)))["controls"])
        kinds = sorted(c.type for pb in arm.pose.bones for c in controls.of(pb))
        assert kinds == sorted(c["kind"] for c in data["controls"])
    assert arm.pose.bones["c2"].bone.length == 1, "a chain's tip is where its last bone ends"


def test_a_constraint_the_engine_does_not_play_refuses_the_export():
    arm = fresh(REACHING)
    arm.pose.bones["follower"].constraints[0].mix_mode = "ADD"
    try:
        pieces.write(CTX)
    except controls.ControlError as e:
        assert "mix_mode" in str(e)
    else:
        raise AssertionError("exported a Copy Rotation the engine would play differently")


def test_blender_and_the_engine_solve_the_constraints_alike():
    arm = fresh(REACHING)
    pose = arm.pose.bones
    pose["goal"].location = (0, 1.0, 1.0)
    pose["turner"].rotation_euler = (0, 0, 0.7)
    pose["mark"].location = (1.0, 2.0, 0.5)
    CTX.view_layer.update()
    at = lambda name: list(convert.engine_world(pose[name].matrix).translation)
    document = {"poses": [{"values": settings(arm), "pieces": {n: engine_matrix(pose[n]) for n in ("follower", "slider")}, "points": {"end": at("end")}}]}
    report = probe(MECH, document)
    assert report["piece_error"] < 1e-3, f"{report['worst']} is {report['piece_error']} off"
    assert (mathutils.Vector(at("end")) - mathutils.Vector((0, 1.0, 1.0))).length < 1e-2, "Blender's chain reaches the goal"
    assert 1.9 < at("slider")[2] - at("anchor")[2] < 2.1, "the slider is pulled in to its distance"


def test_a_spline_ik_chain_lies_along_its_curve_in_blender_and_the_engine():
    """The curves differ in their end conditions, so the chains end within a twentieth of their length of each other."""
    arm = fresh(CHAINED)
    pose = arm.pose.bones
    pose["h3"].location = (0.2, -0.3, 0.1)
    CTX.view_layer.update()
    end = list(convert.engine_world(pose["end"].matrix).translation)
    report = probe(MECH, {"poses": [{"values": settings(arm), "points": {"end": end}}]})
    assert report["piece_error"] < 0.15, f"the engine's chain ends {report['piece_error']} from Blender's"


def test_a_mirrored_part_is_the_same_part_on_the_other_side():
    data = {"pieces": [
        {"name": "body", "parent": -1},
        {"name": "arm.L", "parent": 0, "rest_at": [0.5, 0.1, 0], "rest_turn": [0, 0.4, 0.2], "free": 2, "lo": [0, -1, 0, 0, 0, 0], "hi": [0, 0.5, 0, 0, 0, 0],
         "pose": [0, 0.2, 0, 0, 0, 0], "size": [0.2, 0.2, 0.2], "centre": [0.1, 0, 0]},
        {"name": "hand.L", "parent": 1, "rest_at": [0.3, 0, 0], "free": 4, "size": [0.1, 0.1, 0.1]},
    ]}
    arm = fresh(data)
    made = pieces.duplicate(CTX, ["arm.L"], mirror=True)
    CTX.view_layer.update()
    assert made == ["arm.R", "hand.R"] and pieces.bones(arm) == ["body", "arm.L", "arm.R", "hand.L", "hand.R"]
    flip = mathutils.Matrix.Diagonal((-1, 1, 1, 1))
    pose = arm.pose.bones
    for side in ("arm", "hand"):
        want = flip @ pose[f"{side}.L"].matrix @ flip
        assert all(abs(a - b) < 1e-4 for ra, rb in zip(want, pose[f"{side}.R"].matrix) for a, b in zip(ra, rb)), side
    mirrored = convert.full(pieces.write(CTX))["pieces"][2]
    close(mirrored["pose"], [0, -0.2, 0, 0, 0, 0])
    close([mirrored["lo"][1], mirrored["hi"][1]], [-0.5, 1.0])
    close(mirrored["centre"], [-0.1, 0, 0])
    pieces.duplicate(CTX, ["arm.L"])
    assert {"arm.L.001", "hand.L.001"} <= set(pieces.bones(arm)), "a copy takes a number"


def test_a_detached_bone_keeps_its_level_in_blender_and_the_engine():
    data = {"pieces": [
        {"name": "body", "parent": -1, "free": ROTATE_Z},
        {"name": "neck", "parent": 0, "rest_at": [0, 1, 0], "rest_turn": [0.2, 0, 0], "free": ROTATE_X},
        {"name": "head", "parent": 1, "rest_at": [0, 1, 0], "rest_turn": [0, 0, 0.3], "free": ROTATE_Y, "detached": True, "size": [0.3, 0.3, 0.3]},
    ]}
    arm = fresh(data)
    close(pieces.write(CTX)["pieces"], convert.lean(convert.clean(convert.full(data)))["pieces"], tolerance=1e-4)
    assert not arm.data.bones["head"].use_inherit_rotation and arm.data.bones["neck"].use_inherit_rotation
    pose = arm.pose.bones
    pose["body"].rotation_euler = (0, 0, 0.9)
    pose["neck"].rotation_euler = (0.4, 0, 0)
    pose["head"].rotation_euler = (0, 0.5, 0)
    CTX.view_layer.update()
    report = probe(MECH, {"poses": [{"values": settings(arm), "pieces": {pb.name: engine_matrix(pb) for pb in pose}}]})
    assert report["piece_error"] < 1e-4, f"{report['worst']} is {report['piece_error']} off"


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
