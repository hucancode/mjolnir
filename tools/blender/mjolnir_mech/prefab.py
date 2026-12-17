"""Rig pieces put into a rig: a joint or a whole rig bolted onto a bone, and couplings. Rigs here are the .mech dicts."""
import mathutils

from . import convert

WEIGHTS = {
    "RAMP": "bend * (0.6 + 0.4 * ({copy} + 1) / {copies}) + curl * (2 * {copy} / max({copies} - 1, 1) - 1)",
    "EQUAL": "bend / {copies} + curl * (2 * {copy} / max({copies} - 1, 1) - 1)",
}


def merge(rig, part, at, place, rename):
    """Bolt rig `part` onto bone `at` of `rig`, in place: part's bone 0 is `at` moved by `place` (a Matrix in at's frame),
    so its nodes ride `at` and its children hang from it; its channels and the drivers on them are left behind. Every
    other bone is named `rename(name)`. Raises ValueError on a name the rig already has."""
    taken = {b["name"] for b in rig["bones"]}
    base = len(rig["bones"]) - 1
    held = place @ convert.matrix(part["bones"][0]["rest"])
    for b in part["bones"][1:]:
        name = rename(b["name"])
        if name in taken:
            raise ValueError(f"the rig has a bone named {name} already")
        rest = convert.flat(held @ convert.matrix(b["rest"])) if b["parent"] == 0 else b["rest"]
        rig["bones"].append({"name": name, "parent": at if b["parent"] == 0 else base + b["parent"], "rest": rest})
    for n in part["nodes"]:
        local = convert.flat(held @ convert.matrix(n["local"])) if n["bone"] == 0 else n["local"]
        rig["nodes"].append({**n, "bone": at if n["bone"] == 0 else base + n["bone"], "local": local})
    kept = [i for i, c in enumerate(part["channels"]) if c["bone"] != 0]
    moved = {i: len(rig["channels"]) + k for k, i in enumerate(kept)}
    rig["channels"] += [{**part["channels"][i], "bone": base + part["channels"][i]["bone"]} for i in kept]
    for d in part["drivers"]:
        if d["channel"] in moved and all(v["channel"] in moved for v in d["vars"]):
            rig["drivers"].append({"channel": moved[d["channel"]], "expression": d["expression"],
                                   "vars": [{"name": v["name"], "channel": moved[v["channel"]]} for v in d["vars"]]})


def coupling(rig, chain, axis, name, weights="RAMP"):
    """Spread two control bones over the `axis` channels of bones `chain` (indices, root first), in place: one number,
    `<name>.bend`'s turn, bends the whole chain, and `<name>.curl`'s turns its ends opposite ways. The controls hang
    where the chain starts. Raises ValueError when a bone of the chain has no channel on `axis`."""
    on = {(c["bone"], c["axis"]): i for i, c in enumerate(rig["channels"])}
    targets = []
    for b in chain:
        if (b, axis) not in on:
            raise ValueError(f"{rig['bones'][b]['name']} has no {axis} channel")
        targets.append(on[(b, axis)])
    first = rig["bones"][chain[0]]
    controls = []
    for control in ("bend", "curl"):
        rig["bones"].append({"name": f"{name}.{control}", "parent": first["parent"], "rest": first["rest"]})
        rig["channels"].append({"bone": len(rig["bones"]) - 1, "axis": "ROTATE_X", "lo": 0.0, "hi": 0.0, "base": 0.0})
        controls.append(len(rig["channels"]) - 1)
    rig["drivers"][:] = [d for d in rig["drivers"] if d["channel"] not in targets]
    for copy, target in enumerate(targets):
        rig["drivers"].append({"channel": target, "expression": WEIGHTS[weights].format(copy=copy, copies=len(targets)),
                               "vars": [{"name": "bend", "channel": controls[0]}, {"name": "curl", "channel": controls[1]}]})


def bone_frame(arm, bone, world):
    """`world` (a Blender world Matrix) in the frame of `bone` at rest."""
    return (arm.matrix_world @ arm.data.bones[bone].matrix_local).inverted() @ world

