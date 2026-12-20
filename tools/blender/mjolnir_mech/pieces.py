"""A mech (a .mech file of pieces) as an object tree and back, object for object.

A piece is an object in the Mech collection, its holder its parent. It sits where the object sits: its parent inverse, its
location, its rotation in its rotation mode. What may move is what is not locked (lock_location, lock_rotation), held in a
Limit Location or Limit Rotation constraint where there is one. Its look is its mesh's bounds, the unit it is made of and its
material's name and its mate the size of its joint's hardware.
Nothing here is a bone and nothing here asks the engine anything: the engine makes the joints and hardware when it loads
the file.
"""
import json
from collections import namedtuple

import bmesh
import bpy
import mathutils

from . import anim, convert

MECH = "Mech"
ANCHOR = "Mech Root"
UNITS = ["BOX", "WEDGE", "CYLINDER", "HALF_CYLINDER", "QUARTER_CYLINDER", "CONE", "SPHERE", "PILL_RING", "BOWL"]
ORDERS = ["XYZ", "XZY", "YXZ", "YZX", "ZXY", "ZYX"]
ONE = 1e-4


class RigError(Exception):
    pass


def collection(scene):
    coll = bpy.data.collections.get(MECH)
    if coll is None:
        coll = bpy.data.collections.new(MECH)
        scene.collection.children.link(coll)
    return coll


def anchor(scene):
    """The empty every root piece hangs from: Blender applies a parent inverse only under a parent, and a root's rest is one."""
    coll = collection(scene)
    a = bpy.data.objects.get(ANCHOR)
    if a is None:
        a = bpy.data.objects.new(ANCHOR, None)
        coll.objects.link(a)
    return a


def objects(scene):
    """The pieces' objects, parents before their children, siblings by name."""
    coll = bpy.data.collections.get(MECH)
    if coll is None:
        return []
    mine = {o.name: o for o in coll.objects if o.name != ANCHOR}
    out, queue = [], sorted((o for o in mine.values() if o.parent is None or o.parent.name not in mine), key=lambda o: o.name)
    while queue:
        o = queue.pop(0)
        out.append(o)
        queue += sorted((c for c in mine.values() if c.parent == o), key=lambda c: c.name)
    return out


Parts = namedtuple("Parts", "head rest look")


def parts(objs):
    """The rigid parts of `objs` as the engine finds them (mjolnir/mech/mate.odin, rig_parts): a piece with an unlocked axis or
    no holder heads the pieces welded under it. Per object by name: its head, its placement in its head's frame, and for a
    head its look (centre, size) in the engine's axes (and a welded piece with a look of its own has it): the head's own; a head with none has the box around the looks welded to
    it; a part with no look at all is a link, a slab across the middle of its run to the pivot of each child, as wide as the
    part that child carries."""
    names = {o.name: o for o in objs}
    held = lambda o: o.parent if o.parent is not None and o.parent.name in names else None
    head, rest, low, high = {}, {}, {}, {}
    for o in objs:
        q = held(o)
        welded = q is not None and not any(freedom(o))
        head[o.name] = head[q.name] if welded else o.name
        rest[o.name] = rest[q.name] @ convert.engine_frame(o.matrix_parent_inverse @ o.matrix_basis) if welded else mathutils.Matrix.Identity(4)
        centre, size = look(o)
        if any(size) and (head[o.name] == o.name or not any(look(names[head[o.name]])[1])):
            lo, hi = low.setdefault(head[o.name], [float("inf")] * 3), high.setdefault(head[o.name], [-float("inf")] * 3)
            for i in range(8):
                corner = rest[o.name] @ mathutils.Vector([c + s * (0.5 if i >> k & 1 else -0.5) for k, (c, s) in enumerate(zip(centre, size))])
                for a in range(3):
                    lo[a], hi[a] = min(lo[a], corner[a]), max(hi[a], corner[a])
    looks, carry = {}, {}
    for o in reversed([o for o in objs if head[o.name] == o.name]):
        lookless = o.name not in low
        lo = [float("inf")] * 3 if lookless else low[o.name]
        hi = [-float("inf")] * 3 if lookless else high[o.name]
        carry[o.name] = [b - a for a, b in zip(lo, hi)]
        run_lo, run_hi = [0.0] * 3, [0.0] * 3
        for c in objs:
            q = held(c)
            if not lookless or q is None or head[q.name] != o.name:
                continue
            placed = rest[q.name] @ convert.engine_frame(c.matrix_parent_inverse)
            pivot = placed.translation
            along = max(range(3), key=lambda a: abs(pivot[a]))
            for a in range(3):
                wide = sum(abs(placed[a][k]) * carry[c.name][k] for k in range(3)) if head[c.name] == c.name and a != along else 0.0
                middle = pivot[a] / 2 if a == along else pivot[a]
                lo[a], hi[a] = min(lo[a], middle - wide / 2), max(hi[a], middle + wide / 2)
                run_lo[a], run_hi[a] = min(run_lo[a], min(0.0, pivot[a]) - wide / 2), max(run_hi[a], max(0.0, pivot[a]) + wide / 2)
        if lookless:
            carry[o.name] = [b - a for a, b in zip(run_lo, run_hi)]
        if lo[0] > hi[0]:
            lo, hi = [0.0] * 3, [0.0] * 3
        looks[o.name] = [(a + b) / 2 for a, b in zip(lo, hi)], [b - a for a, b in zip(lo, hi)]
    for o in objs:
        if head[o.name] != o.name and any(look(o)[1]):
            looks[o.name] = look(o)
    return Parts(head, rest, looks)


def look(o):
    """The centre and size of the mesh of object `o` in the engine's axes."""
    if o.type != "MESH":
        return [0.0] * 3, [0.0] * 3
    corners = [mathutils.Vector(c) for c in o.bound_box]
    low = mathutils.Vector([min(c[i] for c in corners) for i in range(3)])
    high = mathutils.Vector([max(c[i] for c in corners) for i in range(3)])
    centre = [0.0 if abs(v) < 1e-6 else v for v in convert.engine_vector((low + high) / 2)]
    return centre, [abs(v) for v in convert.engine_vector(high - low)]


def face_exit(box, at):
    """The engine's face (PX NX PY NY PZ NZ as 0..5) of `box` (centre, size) that a line from its centre to `at` leaves by."""
    centre, size = box
    d = [p - c for p, c in zip(at, centre)]
    far = 0
    for a in (1, 2):
        if abs(d[a]) * max(size[far], 1e-6) > abs(d[far]) * max(size[a], 1e-6):
            far = a
    return 2 * far + (1 if d[far] < 0 else 0)


def freedom(o):
    """The six engine axes (turns, then slides) object `o` may move on: the ones it has not locked."""
    return [not f for f in convert.engine_flags(o.lock_rotation) + convert.engine_flags(o.lock_location)]


def lock(o, free):
    """Lock the axes of object `o` that the six engine axes `free` leave out."""
    o.lock_rotation = [not f for f in convert.blender_flags(free[:3])]
    o.lock_location = [not f for f in convert.blender_flags(free[3:])]


def _limits(o):
    lo, hi = [[0.0] * 3, [0.0] * 3], [[0.0] * 3, [0.0] * 3]
    for c in o.constraints:
        if c.type not in ("LIMIT_ROTATION", "LIMIT_LOCATION"):
            raise RigError(f"{o.name}: a {c.type} constraint; a piece only has limits")
        if c.owner_space != "LOCAL":
            raise RigError(f"{o.name}: a limit in {c.owner_space} space; limits are in the object's local space")
        k = 0 if c.type == "LIMIT_ROTATION" else 1
        for i, a in enumerate("xyz"):
            if k == 0 and getattr(c, f"use_limit_{a}"):
                lo[0][i], hi[0][i] = getattr(c, f"min_{a}"), getattr(c, f"max_{a}")
            if k == 1 and getattr(c, f"use_min_{a}") and getattr(c, f"use_max_{a}"):
                lo[1][i], hi[1][i] = getattr(c, f"min_{a}"), getattr(c, f"max_{a}")
    return lo, hi


def piece(o, parent):
    """Object `o` as a piece, under piece `parent` (-1 for none)."""
    if any(abs(s - 1) > ONE for s in o.scale):
        raise RigError(f"{o.name}: scaled {tuple(round(s, 4) for s in o.scale)}; apply its scale (a joint has none)")
    inverse = convert.engine_frame(o.matrix_parent_inverse)
    if any(abs(s - 1) > ONE for s in inverse.to_scale()):
        raise RigError(f"{o.name}: its parent inverse is scaled; apply the scale of its parent")
    if o.rotation_mode in ORDERS:
        order, angles = o.rotation_mode, list(o.rotation_euler)
    else:
        order, angles = "XYZ", list(o.matrix_basis.to_euler("XYZ"))
    stops_lo, stops_hi = _limits(o)
    lo_r, hi_r = convert.engine_stops(stops_lo[0], stops_hi[0])
    lo_m, hi_m = convert.engine_stops(stops_lo[1], stops_hi[1])
    centre, size = look(o)
    material = o.active_material.name if o.type == "MESH" and o.active_material else ""
    return {
        "name": o.name,
        "parent": parent,
        "rest_at": list(inverse.translation),
        "rest_turn": list(inverse.to_euler("XYZ")),
        "order": convert.engine_order(order),
        "pose": convert.engine_values(angles) + convert.engine_values(o.location),
        "free": sum(1 << a for a, f in enumerate(freedom(o)) if f),
        "lo": lo_r + lo_m,
        "hi": hi_r + hi_m,
        "unit": o.mech_unit,
        "param": o.mech_param,
        "material": material,
        "centre": centre,
        "size": size,
        "mate": {"base": o.mech_mate.base, "padding": o.mech_mate.padding, "disc": o.mech_mate.disc, "hidden": o.mech_mate.hidden},
    }


def write(context):
    """The scene's mech as a file's contents: its pieces and the clips keyed on them."""
    scene = context.scene
    os = objects(scene)
    index = {o.name: i for i, o in enumerate(os)}
    pieces = [piece(o, index.get(o.parent.name, -1) if o.parent else -1) for o in os]
    free = {(o.name, convert.AXES[a]) for o in os for a, f in enumerate(freedom(o)) if f}
    clips = {}
    for action in bpy.data.actions:
        name, _, owner = action.name.rpartition(anim.SEPARATOR)
        if name and owner in index:
            clips.setdefault(name, []).append((owner, action))
    drivers = json.loads(scene.get("mech_drivers", "[]"))
    return convert.lean(convert.clean({"pieces": pieces, "clips": [anim.export_clip(n, a, scene, free) for n, a in sorted(clips.items())], "drivers": drivers}))


def save(context, path):
    with open(path, "w") as f:
        f.write(convert.text(write(context)) + "\n")


def _mesh(p):
    """The mesh of a piece's look, sized as the engine sizes its unit: the unit's own proportions, centred where it is."""
    name = f"{p['name']}.look"
    stale = bpy.data.meshes.get(name)
    if stale:
        bpy.data.meshes.remove(stale)
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    if p["unit"] == "SPHERE":
        bmesh.ops.create_uvsphere(bm, u_segments=24, v_segments=12, radius=0.5)
    elif p["unit"] in ("CYLINDER", "CONE"):
        bmesh.ops.create_cone(bm, cap_ends=True, segments=24, radius1=0.5, radius2=0.5 if p["unit"] == "CYLINDER" else 0.0, depth=1)
    else:
        bmesh.ops.create_cube(bm, size=1)
    size, centre = p["size"], convert.blender_vector(p["centre"])
    bmesh.ops.scale(bm, vec=(size[0], size[2], size[1]), verts=bm.verts)
    bmesh.ops.translate(bm, vec=centre, verts=bm.verts)
    bm.to_mesh(mesh)
    bm.free()
    if p["material"]:
        mesh.materials.append(bpy.data.materials.get(p["material"]) or bpy.data.materials.new(p["material"]))
    return mesh


def read(context, data):
    """Make the scene's mech the one in `data` (a file's contents), in place of the one it had."""
    scene = context.scene
    data = convert.full(data)
    scene["mech_drivers"] = json.dumps(data["drivers"])
    names = [p["name"] for p in data["pieces"]]
    twice = sorted({n for n in names if names.count(n) > 1})
    if twice:
        raise RigError(f"pieces share a name, which Blender cannot hold: {', '.join(twice)}")
    if context.object and context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    coll = collection(scene)
    for o in list(coll.objects):
        bpy.data.objects.remove(o)
    for action in [a for a in bpy.data.actions if anim.SEPARATOR in a.name]:
        bpy.data.actions.remove(action)
    made = []
    root = anchor(scene)
    for p in data["pieces"]:
        o = bpy.data.objects.new(p["name"], _mesh(p) if any(p["size"]) else None)
        coll.objects.link(o)
        o.parent = made[p["parent"]] if p["parent"] >= 0 else root
        rest = mathutils.Matrix.Translation(p["rest_at"]) @ mathutils.Euler(p["rest_turn"], "XYZ").to_matrix().to_4x4()
        o.matrix_parent_inverse = convert.blender_frame(rest)
        o.rotation_mode = convert.blender_order(p["order"])
        o.rotation_euler = convert.blender_values(p["pose"][:3])
        o.location = convert.blender_values(p["pose"][3:])
        lock(o, [bool(p["free"] >> a & 1) for a in range(6)])
        o.mech_unit, o.mech_param = p["unit"], p["param"]
        mate = p["mate"]
        o.mech_mate.base, o.mech_mate.padding, o.mech_mate.disc, o.mech_mate.hidden = mate["base"], mate["padding"], mate["disc"], mate["hidden"]
        for kind, k in (("LIMIT_ROTATION", 0), ("LIMIT_LOCATION", 3)):
            lo, hi = convert.blender_stops(p["lo"][k:k + 3], p["hi"][k:k + 3])
            held = [i for i in range(3) if lo[i] < hi[i]]
            if not held:
                continue
            c = o.constraints.new(kind)
            c.owner_space = "LOCAL"
            for i in held:
                a = "xyz"[i]
                for flag in ([f"use_limit_{a}"] if kind == "LIMIT_ROTATION" else [f"use_min_{a}", f"use_max_{a}"]):
                    setattr(c, flag, True)
                setattr(c, f"min_{a}", lo[i])
                setattr(c, f"max_{a}", hi[i])
        made.append(o)
    for clip in data["clips"]:
        anim.import_clip(clip, scene)


def load(context, path):
    with open(path) as f:
        read(context, json.load(f))


def play(context, clip):
    """Show clip `clip`: each object it moves takes its action, every other object stays where it is."""
    scene = context.scene
    frames = None
    for o in objects(scene):
        action = bpy.data.actions.get(anim.action_name(clip, o.name))
        if action is not None:
            anim.assign(o, action)
            frames = action.frame_range if frames is None else (min(frames[0], action.frame_range[0]), max(frames[1], action.frame_range[1]))
    if frames:
        scene.frame_start, scene.frame_end = int(frames[0]), int(frames[1])


class Mate(bpy.types.PropertyGroup):
    base: bpy.props.FloatProperty(name="Base", description="Size of the base plates; 0 takes nine tenths of the joint face's shorter side, at most twice the room the joint has", min=0.0)
    padding: bpy.props.FloatProperty(name="Padding", description="Room the tang has in the clevis; 0 takes an eighteenth of the base", min=0.0)
    disc: bpy.props.BoolProperty(name="Disc", description="Plates are discs, as they are where the part's look is a round unit")
    hidden: bpy.props.BoolProperty(name="Hidden", description="The joint has no hardware")


def register():
    bpy.utils.register_class(Mate)
    bpy.types.Object.mech_unit = bpy.props.EnumProperty(name="Unit", items=[(u, u.replace("_", " ").title(), "") for u in UNITS], default="BOX")
    bpy.types.Object.mech_param = bpy.props.FloatProperty(name="Param", description="A wedge's or arc's taper, a cone's top radius, a pill ring's reach", min=0.0, max=1.0)
    bpy.types.Object.mech_mate = bpy.props.PointerProperty(type=Mate)


def unregister():
    del bpy.types.Object.mech_mate
    del bpy.types.Object.mech_param
    del bpy.types.Object.mech_unit
    bpy.utils.unregister_class(Mate)
