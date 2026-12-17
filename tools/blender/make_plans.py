"""Bake the add-on's body plans, flat rigs without clips, from designs: the examples' and those made here.

    python3 tools/blender/make_plans.py bin/mech
"""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DESIGNS = os.path.join(HERE, "..", "mech", "designs")
PLANS = os.path.join(HERE, "mjolnir_mech", "plans")
WEIGHTS = {
    "RAMP": "bend * (0.6 + 0.4 * (copy + 1) / copies) + curl * (2 * copy / max(copies - 1, 1) - 1)",
    "EQUAL": "bend / copies + curl * (2 * copy / max(copies - 1, 1) - 1)",
}


def source(name):
    with open(os.path.join(DESIGNS, f"{name}.json")) as f:
        model = json.load(f)
    model["clips"] = []
    return model


def joint(name, kind, lo, hi, size=0.0, twist=0.0):
    return {"name": name, "kind": kind, "twist": twist, "gap": [0.0, 0.0], "min": list(lo), "max": list(hi),
            "flip": [False] * 3, "size": size, "extend": 0.0}


def shape(unit, size, position=(0, 0, 0), rotation=(0, 0, 0), param=0.0):
    return {"unit": unit, "param": param, "stretch": False, "glow": False, "position": list(position),
            "rotation": list(rotation), "size": list(size), "mirror": "NONE", "ride": 0}


def slot(name, position, normal=(0, -1, 0), forward=(0, 0, 1), mirror="NONE"):
    return {"name": name, "position": list(position), "normal": list(normal), "forward": list(forward),
            "mirror": mirror, "count": 0, "step": [0.0, 0.0, 0.0]}


def part(name, length=0.0, joints=(), slots=(), shapes=()):
    return {"name": name, "length": length, "joints": list(joints), "slots": list(slots), "shapes": list(shapes)}


def instance(name, of, parent="", at="", repeat=0, taper=0.0, leg=False):
    return {"name": name, "part": of, "parent": parent, "slot": at, "twist": 0.0, "repeat": repeat, "taper": taper,
            "leg": leg, "rig": {"props": [], "drives": []}}


def design(parts, assembly, pattern="ALTERNATE"):
    return {"parts": parts, "assembly": assembly, "pose": [], "pattern": pattern, "clips": [],
            "gait": {"stride": 0.0, "swing": 0.0, "height": 0.0, "shrug": 0.0, "lean": 0.0, "foot": 0.0, "toe": 0.0, "period": [0.0, 0.0]},
            "plant": {"near": 0.04, "blend": 0.25, "speed": 3.0}}


def couple(rigs, control, chain, joint, axis, weights):
    """Props `<chain>_bend` and `<chain>_curl` on the control instance, spread over the chain's copies of `joint`."""
    bend, curl = f"{chain}_bend", f"{chain}_curl"
    props = rigs[control].setdefault("props", [])
    props += [{"name": n, "value": 0.0} for n in (bend, curl) if n not in {p["name"] for p in props}]
    rigs[chain].setdefault("drives", []).append({
        "target": f"{chain}.{joint}", "index": axis, "expression": WEIGHTS[weights],
        "vars": [{"name": "bend", "value": f"{control}.{bend}", "component": 0}, {"name": "curl", "value": f"{control}.{curl}", "component": 0}]})


def serpent():
    wide = [-0.35, -0.35, -0.35], [0.35, 0.35, 0.35]
    model = design(
        [part("head", joints=[joint("pitch", "BALL", [-1, -1, -1], [1, 1, 1])],
              slots=[slot("back", (0, -0.3, -0.3), (0, 0, -1), (1, 0, 0))], shapes=[shape("SPHERE", (0.7, 0.55, 0.9))]),
         part("segment", length=0.5, joints=[joint("bend", "BALL", *wide, size=0.5)],
              shapes=[shape("CONE", (0.5, 0.5, 0.5), (0, -0.25, 0), param=0.9)])],
        [instance("head", "head"), instance("body", "segment", "head", "back", repeat=16, taper=0.95)])
    rigs = {i["name"]: i["rig"] for i in model["assembly"]}
    couple(rigs, "head", "body", "bend", 2, "EQUAL")
    couple(rigs, "head", "body", "bend", 0, "RAMP")
    return model


def arm():
    reach = [-1.5, -1.5, -1.5], [1.5, 1.5, 1.5]
    model = design(
        [part("base", slots=[slot("shoulder", (0, -0.2, 0))], shapes=[shape("CYLINDER", (1.0, 0.4, 1.0))]),
         part("upper", joints=[joint("shoulder", "BALL", *reach, size=0.9)], slots=[slot("elbow", (0, -1.4, 0))],
              shapes=[shape("BOX", (0.35, 1.2, 0.35), (0, -0.7, 0))]),
         part("forearm", joints=[joint("elbow", "HINGE", [0, 0, 0], [2.4, 0, 0], size=0.7)], slots=[slot("wrist", (0, -1.2, 0))],
              shapes=[shape("BOX", (0.3, 1.0, 0.3), (0, -0.6, 0))]),
         part("hand", joints=[joint("wrist", "BALL", [-1, -1, -1], [1, 1, 1], size=0.5)],
              slots=[slot("finger", (0.15, -0.45, 0), (1, 0, 0), (0, 1, 0), "X")], shapes=[shape("BOX", (0.4, 0.3, 0.2), (0, -0.2, 0))]),
         part("finger", joints=[joint("grip", "HINGE", [-0.9, 0, 0], [0, 0, 0], size=0.3)],
              shapes=[shape("WEDGE", (0.12, 0.4, 0.1), (0, -0.2, 0))])],
        [instance("base", "base"), instance("upper", "upper", "base", "shoulder"), instance("forearm", "forearm", "upper", "elbow"),
         instance("hand", "hand", "forearm", "wrist"), instance("finger", "finger", "hand", "finger")])
    return model


cli = os.path.abspath(sys.argv[1])
work = tempfile.mkdtemp(prefix="plans")
designs = {"quadruped": source("tiger"), "humanoid": source("atlas"), "winged": source("winged"), "serpent": serpent(), "arm": arm(), "hexapod": source("hexapod"), "quadrupod": source("quadrupod"), "octopod": source("octopod")}
for plan, model in designs.items():
    path = os.path.join(work, f"{plan}.json")
    with open(path, "w") as f:
        json.dump(model, f)
    with open(os.path.join(PLANS, f"{plan}.mech"), "w") as f:
        subprocess.run([cli, "dress", path], stdout=f, check=True)
