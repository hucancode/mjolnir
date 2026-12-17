"""Joints as the engine's rules make them: a kind, stops and a size, asked of `mech joint` as bones, channels and the
hardware nodes dressing them, and never worked out here."""
import json

from . import cli

KINDS = ["HINGE", "PIN", "CARDAN", "BALL", "PIVOT", "SLIDE", "DISC"]
STOP_LABELS = {
    "HINGE": ["Angle"],
    "PIN": ["Angle"],
    "CARDAN": ["Swing X", "Swing Z"],
    "PIVOT": ["Turn"],
    "BALL": ["X", "Y", "Z"],
    "SLIDE": ["X", "Y", "Z"],
    "DISC": ["Spin", "Abduct", "Twist"],
}


def joint(name, kind, lo, hi, size, extend, socket):
    """The joint as a rig whose bone 0 holds it, and the problems its hardware has over its stops. `socket` is where it
    bolts on, in the holder's frame: {position, normal, forward}."""
    spec = {"joint": {"name": name, "kind": kind, "min": list(lo), "max": list(hi), "size": size, "extend": extend}, "socket": socket, "look": {}}
    made = cli.run(["joint"], stdin=json.dumps(spec))
    return made["rig"], made["problems"] or []
