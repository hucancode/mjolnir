"""A design as a .mech file and back. The file is the engine's own JSON (mech.Model); the scene is the design."""
import json

import bpy
import mathutils

from . import anim, convert, model as design, units

PARTS = "Parts"


def parts_collection(scene):
    root = bpy.data.collections.get(PARTS)
    if root is None:
        root = bpy.data.collections.new(PARTS)
        scene.collection.children.link(root)
    return root


def _joint(j):
    return {"name": j.name, "kind": j.kind, "bare": j.bare, "twist": j.twist, "extend": j.extend, "size": j.size, "min": list(j.min), "max": list(j.max), "flip": [bool(f) for f in j.flip]}


def _euler(o):
    if o.rotation_mode == convert.SHAPE_EULER_ORDER:
        return tuple(o.rotation_euler)
    return tuple(o.matrix_basis.to_3x3().normalized().to_euler(convert.SHAPE_EULER_ORDER))


def _shape(o):
    p = o.mjolnir_shape
    return {
        "unit": p.unit,
        "param": p.param,
        "stretch": p.stretch,
        "glow": p.glow,
        "position": convert.to_engine(o.location),
        "rotation": convert.euler_to_engine(_euler(o)),
        "size": convert.scale_to_engine(o.scale),
        "mirror": p.mirror,
    }


def _direction(v):
    """A slot's direction to 6 places: it is kept as an orientation, which only holds a direction to rounding noise."""
    return [round(x, 6) + 0.0 for x in convert.to_engine(v)]


def _slot(o):
    basis = o.matrix_basis.to_3x3().normalized()
    p = o.mjolnir_slot
    return {
        "name": p.name,
        "position": convert.to_engine(o.location),
        "normal": _direction(basis.col[2]),
        "forward": _direction(basis.col[0]),
        "mirror": p.mirror,
        "count": p.count,
        "step": convert.to_engine(p.step),
    }


def _part(coll):
    p = coll.mjolnir_part
    objects = sorted(coll.objects, key=lambda o: o.name)
    return {
        "name": coll.name,
        "length": p.length,
        "joints": [_joint(j) for j in p.joints],
        "slots": [_slot(o) for o in objects if o.type == "EMPTY"],
        "shapes": [_shape(o) for o in objects if o.type == "MESH"],
    }


def _instance(i):
    return {"name": i.name, "part": i.part, "parent": i.parent, "slot": i.slot, "twist": i.twist, "repeat": i.repeat, "taper": i.taper, "leg": i.leg}


def model_dict(scene, built=None):
    """The scene's design as a mech.Model. With `built` (the engine's build of it) its actions go in as clips."""
    gait = json.loads(scene.mjolnir_gait)
    return convert.clean({
        "parts": [_part(c) for c in parts_collection(scene).children],
        "assembly": [_instance(i) for i in scene.mjolnir_assembly],
        "pose": json.loads(scene.mjolnir_pose),
        "pattern": gait["pattern"],
        "gait": gait["gait"],
        "clips": anim.export_clips(scene, built) if built else [],
    })


def write(scene, path, built=None):
    with open(path, "w") as f:
        json.dump(model_dict(scene, built), f, indent=1)


def clear(scene):
    for coll in list(parts_collection(scene).children):
        for o in list(coll.objects):
            bpy.data.objects.remove(o)
        bpy.data.collections.remove(coll)
    scene.mjolnir_assembly.clear()


def _slot_rotation(normal, forward):
    z = mathutils.Vector(convert.to_blender(normal)).normalized()
    x = mathutils.Vector(convert.to_blender(forward))
    x = (x - z * x.dot(z)).normalized()
    return mathutils.Matrix((x, z.cross(x), z)).transposed().to_euler()


def apply_model(scene, data):
    """Make the scene the design `data` (a mech.Model) describes, its clips actions."""
    clear(scene)
    root = parts_collection(scene)
    for part in data["parts"]:
        coll = bpy.data.collections.new(part["name"])
        root.children.link(coll)
        props = coll.mjolnir_part
        props.length = part["length"]
        for j in part["joints"]:
            item = props.joints.add()
            for key in ("name", "kind", "bare", "twist", "extend", "min", "max", "flip"):
                setattr(item, key, j.get(key, [False] * 3 if key == "flip" else None))
            item.size = j["size"] or 1.0
        for i, s in enumerate(part["shapes"]):
            o = bpy.data.objects.new(f"{part['name']}.shape{i:03d}", units.shape_mesh(s["unit"], s["param"]))
            coll.objects.link(o)
            p = o.mjolnir_shape
            p.unit, p.param, p.stretch, p.glow, p.mirror = s["unit"], s["param"], s["stretch"], s["glow"], s["mirror"]
            o.rotation_mode = convert.SHAPE_EULER_ORDER
            o.location = convert.to_blender(s["position"])
            o.rotation_euler = convert.euler_to_blender(s["rotation"])
            o.scale = convert.scale_to_blender(s["size"])
        for s in part["slots"]:
            o = bpy.data.objects.new(f"{part['name']}.{s['name']}", None)
            o.empty_display_type = "SINGLE_ARROW"
            coll.objects.link(o)
            p = o.mjolnir_slot
            p.name, p.mirror, p.count = s["name"], s["mirror"], s["count"]
            p.step = convert.to_blender(s["step"])
            o.location = convert.to_blender(s["position"])
            o.rotation_euler = _slot_rotation(s["normal"], s["forward"])
    for i in data["assembly"]:
        item = scene.mjolnir_assembly.add()
        for key in ("name", "part", "parent", "slot", "twist", "repeat", "taper", "leg"):
            setattr(item, key, i[key])
    scene.mjolnir_gait = json.dumps({"pattern": data["pattern"], "gait": data["gait"]})
    scene.mjolnir_pose = json.dumps(data["pose"])
    for clip in data["clips"]:
        anim.import_clip(clip, scene)


def read(scene, path):
    with open(path) as f:
        apply_model(scene, json.load(f))
