"""A mech (a .mech file of pieces) as an armature and back, bone for bone.

A piece is a bone of the Mech armature, its holder the bone's parent. Its rest is where the bone lies, its pose the bone's
location and rotation in its rotation mode; what may move is what is not locked (lock_location, lock_rotation, lock_ik), held in a
Limit Location or Limit Rotation constraint where there is one. Its look is the mesh parented to the bone (its bounds, its
unit, its material's name), its mate the size of its joint's hardware. Controls are the bones' other constraints
(controls.py), clips the armature's actions (anim.py).
The engine makes the joints and hardware when it loads the file; nothing here asks it.
"""
import json
import re

import bmesh
import bpy
import mathutils

from . import anim, controls, convert, drivers, parts

MECH = "Mech"
UNITS = ["BOX", "WEDGE", "CYLINDER", "HALF_CYLINDER", "QUARTER_CYLINDER", "CONE", "SPHERE", "PILL_RING", "BOWL"]
ORDERS = ["XYZ", "XZY", "YXZ", "YZX", "ZXY", "ZYX"]
ONE = 1e-4
SWAPS = [("L", "R"), ("l", "r"), ("Left", "Right"), ("left", "right")]


class RigError(Exception):
    pass


def collection(scene):
    coll = bpy.data.collections.get(MECH)
    if coll is None:
        coll = bpy.data.collections.new(MECH)
        scene.collection.children.link(coll)
    return coll


def armature(scene):
    """The mech's armature, or None where the scene has none."""
    arm = bpy.data.objects.get(MECH)
    return arm if arm is not None and arm.type == "ARMATURE" else None


def bones(arm):
    """The names of the bones, parents before their children, siblings by name."""
    out, queue = [], sorted((b for b in arm.data.bones if b.parent is None), key=lambda b: b.name)
    while queue:
        b = queue.pop(0)
        out.append(b.name)
        queue += sorted(b.children, key=lambda c: c.name)
    return out


def looks(arm):
    """The mesh of each bone's look, by bone name."""
    out = {}
    for o in arm.children:
        if o.parent_type == "BONE" and o.type == "MESH":
            if o.parent_bone in out:
                raise RigError(f"{o.parent_bone}: two looks ({out[o.parent_bone].name}, {o.name}); a piece has one")
            out[o.parent_bone] = o
    return out


def _limits(pb):
    lo, hi = [[0.0] * 3, [0.0] * 3], [[0.0] * 3, [0.0] * 3]
    for c in pb.constraints:
        if c.type in controls.KINDS:
            continue
        if c.type not in ("LIMIT_ROTATION", "LIMIT_LOCATION"):
            raise RigError(f"{pb.name}: a {c.type} constraint; a piece has limits and controls")
        if c.owner_space != "LOCAL":
            raise RigError(f"{pb.name}: a limit in {c.owner_space} space; limits are in the bone's local space")
        k = 0 if c.type == "LIMIT_ROTATION" else 1
        for i, a in enumerate("xyz"):
            if k == 0 and getattr(c, f"use_limit_{a}"):
                lo[0][i], hi[0][i] = getattr(c, f"min_{a}"), getattr(c, f"max_{a}")
            if k == 1 and getattr(c, f"use_min_{a}") and getattr(c, f"use_max_{a}"):
                lo[1][i], hi[1][i] = getattr(c, f"min_{a}"), getattr(c, f"max_{a}")
    for i, a in enumerate("xyz"):
        if getattr(pb, f"use_ik_limit_{a}") and lo[0][i] == hi[0][i]:
            lo[0][i], hi[0][i] = getattr(pb, f"ik_min_{a}"), getattr(pb, f"ik_max_{a}")
    return lo[0] + lo[1], hi[0] + hi[1]


def _look(b, o):
    """The centre and size of mesh `o` in the piece's axes."""
    if o is None:
        return [0.0] * 3, [0.0] * 3
    m = mathutils.Matrix.Translation((0, b.length, 0)) @ o.matrix_parent_inverse @ o.matrix_basis
    corners = [m @ mathutils.Vector(c) for c in o.bound_box]
    low = [min(c[i] for c in corners) for i in range(3)]
    high = [max(c[i] for c in corners) for i in range(3)]
    return [0.0 if abs(v) < 1e-6 else v for v in ((l + h) / 2 for l, h in zip(low, high))], [h - l for l, h in zip(low, high)]


def _snap(values):
    """`values` with the f32 dust of a matrix product taken off, so that what a file leaves at zero stays there."""
    return [0.0 if abs(v) < 1e-6 else v for v in values]


def piece(arm, name, parent, o):
    """Bone `name` as a piece, under piece `parent` (-1 for none), its look the mesh `o` (or None)."""
    pb = arm.pose.bones[name]
    b = pb.bone
    if any(abs(s - 1) > ONE for s in pb.scale):
        raise RigError(f"{name}: scaled {tuple(round(s, 4) for s in pb.scale)}; a joint has none")
    rest = convert.engine_world(b.matrix_local) if b.parent is None else b.parent.matrix_local.inverted() @ b.matrix_local
    detached = not b.use_inherit_rotation
    turn = convert.engine_world(b.matrix_local) if detached else rest
    if pb.rotation_mode in ORDERS:
        order, angles = pb.rotation_mode, list(pb.rotation_euler)
    else:
        order, angles = "XYZ", list(pb.matrix_basis.to_euler("XYZ"))
    free = [not (r or k) for r, k in zip(pb.lock_rotation, (pb.lock_ik_x, pb.lock_ik_y, pb.lock_ik_z))] + [not f for f in pb.lock_location]
    lo, hi = _limits(pb)
    centre, size = _look(b, o)
    return {
        "name": name,
        "parent": parent,
        "rest_at": _snap(rest.translation),
        "rest_turn": _snap(turn.to_euler("XYZ")),
        "order": order,
        "pose": angles + list(pb.location),
        "free": sum(1 << a for a, f in enumerate(free) if f),
        "lo": lo,
        "hi": hi,
        "stiff": [getattr(pb, f"ik_stiffness_{a}") for a in "xyz"],
        "unit": b.mech_unit,
        "param": b.mech_param,
        "material": o.active_material.name if o and o.active_material else "",
        "centre": centre,
        "size": size,
        "mate": {"size": b.mech_mate.size, "hidden": b.mech_mate.hidden},
        "detached": detached,
    }


def pieces_of(arm):
    """The pieces of `arm`, parents first, every field written."""
    names = bones(arm)
    index = {n: i for i, n in enumerate(names)}
    owners = looks(arm)
    return [piece(arm, n, index[arm.data.bones[n].parent.name] if arm.data.bones[n].parent else -1, owners.get(n)) for n in names]


def write(context):
    """The scene's mech as a file's contents: its pieces, drivers, clips and controls."""
    scene = context.scene
    arm = armature(scene)
    ps = pieces_of(arm) if arm else []
    free = {(p["name"], convert.AXES[a]) for p in ps for a, f in enumerate(parts.freedom(p)) if f}
    clips = [anim.export_clip(a, scene, free) for a in anim.clips()]
    ctl = controls.write(arm, [p["name"] for p in ps]) if arm else []
    return convert.lean(convert.clean({"pieces": ps, "drivers": drivers.write(arm) if arm else [], "clips": clips, "controls": ctl}))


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
        bmesh.ops.rotate(bm, verts=bm.verts, cent=(0, 0, 0), matrix=mathutils.Matrix.Rotation(-1.5707963267948966, 3, "X"))
    else:
        bmesh.ops.create_cube(bm, size=1)
    bmesh.ops.scale(bm, vec=p["size"], verts=bm.verts)
    bmesh.ops.translate(bm, vec=p["centre"], verts=bm.verts)
    bm.to_mesh(mesh)
    bm.free()
    if p["material"]:
        mesh.materials.append(bpy.data.materials.get(p["material"]) or bpy.data.materials.new(p["material"]))
    return mesh


def _lock(pb, free):
    pb.lock_rotation = [not f for f in free[:3]]
    pb.lock_location = [not f for f in free[3:]]
    pb.lock_ik_x, pb.lock_ik_y, pb.lock_ik_z = pb.lock_rotation
    pb.lock_scale = (True, True, True)


def _stops(pb, p):
    for i, a in enumerate("xyz"):
        setattr(pb, f"ik_stiffness_{a}", p["stiff"][i])
    for kind, k in (("LIMIT_ROTATION", 0), ("LIMIT_LOCATION", 3)):
        held = [i for i in range(3) if p["lo"][k + i] < p["hi"][k + i]]
        if not held:
            continue
        c = pb.constraints.new(kind)
        c.owner_space = "LOCAL"
        for i in held:
            a = "xyz"[i]
            for flag in ([f"use_limit_{a}"] if kind == "LIMIT_ROTATION" else [f"use_min_{a}", f"use_max_{a}"]):
                setattr(c, flag, True)
            setattr(c, f"min_{a}", p["lo"][k + i])
            setattr(c, f"max_{a}", p["hi"][k + i])
            if k == 0:
                setattr(pb, f"use_ik_limit_{a}", True)
                setattr(pb, f"ik_min_{a}", p["lo"][i])
                setattr(pb, f"ik_max_{a}", p["hi"][i])


def add(context, ps, ctl):
    """Make the pieces `ps` and the controls `ctl` bones and constraints of the mech's armature, which a mech with none gets.
    A bone is as long as the rest of its last child lies from it (what Spline IK fits a chain with), or as its tip says.
    A piece's parent is an index into `ps`, or -1 with its `held` the name of a bone already there (none: a root)."""
    scene = context.scene
    coll = collection(scene)
    arm = armature(scene)
    if arm is None:
        arm = bpy.data.objects.new(MECH, bpy.data.armatures.new(MECH))
        arm.show_in_front = True
        coll.objects.link(arm)
    names = [p["name"] for p in ps]
    twice = sorted({n for n in names if names.count(n) > 1 or n in arm.data.bones})
    if twice:
        raise RigError(f"pieces share a name, which Blender cannot hold: {', '.join(twice)}")
    lengths = {p["name"]: mathutils.Vector(q["rest_at"]).length for q in ps if q["parent"] >= 0 for p in [ps[q["parent"]]] if any(q["rest_at"])}
    lengths |= controls.tips(ctl)
    context.view_layer.objects.active = arm
    bpy.ops.object.mode_set(mode="EDIT")
    edit = arm.data.edit_bones
    for p in ps:
        held = ps[p["parent"]]["name"] if p["parent"] >= 0 else p.get("held")
        rest = parts.rest_matrix(p)
        m = convert.blender_world(rest) if held is None else edit[held].matrix @ rest
        if p["detached"] and held is not None:
            m = mathutils.Matrix.Translation(m.translation) @ convert.blender_world(mathutils.Euler(p["rest_turn"], "XYZ").to_matrix().to_4x4())
        eb = edit.new(p["name"])
        eb.head, eb.tail = m.translation, m.translation + m.col[1].xyz * lengths.get(p["name"], controls.BONE)
        eb.matrix = m
        eb.parent = edit[held] if held else None
        eb.use_inherit_rotation = not p["detached"]
    bpy.ops.object.mode_set(mode="OBJECT")
    for p in ps:
        pb = arm.pose.bones[p["name"]]
        pb.rotation_mode = p["order"]
        pb.rotation_euler = p["pose"][:3]
        pb.location = p["pose"][3:]
        _lock(pb, [bool(p["free"] >> a & 1) for a in range(6)])
        pb.bone.mech_unit, pb.bone.mech_param = p["unit"], p["param"]
        pb.bone.mech_mate.size, pb.bone.mech_mate.hidden = p["mate"]["size"], p["mate"]["hidden"]
        _stops(pb, p)
        if any(p["size"]):
            o = bpy.data.objects.new(f"{p['name']}.look", _mesh(p))
            coll.objects.link(o)
            o.parent, o.parent_type, o.parent_bone = arm, "BONE", p["name"]
            o.matrix_parent_inverse = mathutils.Matrix.Translation((0, -pb.bone.length, 0))
    controls.read(arm, ctl, coll)
    return arm


def read(context, data):
    """Make the scene's mech the one in `data` (a file's contents), in place of the one it had."""
    scene = context.scene
    data = convert.full(data)
    if context.object and context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    coll = collection(scene)
    for o in list(coll.objects):
        bpy.data.objects.remove(o)
    for a in list(bpy.data.armatures) + list(bpy.data.curves):
        bpy.data.batch_remove([a])
    for action in anim.clips():
        bpy.data.actions.remove(action)
    arm = add(context, data["pieces"], data["controls"])
    drivers.read(arm, data["drivers"])
    for clip in data["clips"]:
        anim.import_clip(clip, scene)


def load(context, path):
    with open(path) as f:
        read(context, json.load(f))


def play(context, clip):
    """Show clip `clip` on the armature."""
    arm = armature(context.scene)
    action = bpy.data.actions[clip]
    anim.assign(arm, action)
    context.scene.frame_start, context.scene.frame_end = int(action.frame_range[0]), int(action.frame_range[1])


def _swapped(name):
    for a, b in SWAPS:
        for x, y in ((a, b), (b, a)):
            m = re.search(rf"(^|[._\- ]){x}($|[._\- ])", name)
            if m:
                return name[:m.start()] + m.group(1) + y + m.group(2) + name[m.end():]
    return None


def _unique(name, taken):
    stem = re.sub(r"\.\d+$", "", name)
    return next(n for n in (f"{stem}.{i:03d}" for i in range(1, 10 ** 6)) if n not in taken)


def _mirrored_stops(lo, hi):
    sign = [1, -1, -1, -1, 1, 1]
    pairs = [sorted((g * a, g * b)) for g, a, b in zip(sign, lo, hi)]
    return [a for a, _ in pairs], [b for _, b in pairs]


def duplicate(context, roots, mirror=False):
    """Copy the bones `roots` with every bone under them, their looks, mates, stops and the controls among them, hung from
    the same holders. A mirror is across x, the L and R of names swapped: the piece is the same piece on the other side, its
    frame S @ frame @ S for S the flip of x, so its turns about y and z, and its slides along x, go the other way."""
    arm = armature(context.scene)
    ps = pieces_of(arm)
    index = {p["name"]: i for i, p in enumerate(ps)}
    chosen, queue = [], [index[r] for r in roots]
    while queue:
        i = queue.pop(0)
        if i not in chosen:
            chosen.append(i)
            queue += [j for j, q in enumerate(ps) if q["parent"] == i]
    chosen.sort()
    taken = {p["name"] for p in ps}
    named = {}
    for i in chosen:
        name = ps[i]["name"]
        twin = _swapped(name) if mirror else None
        named[name] = twin if twin and twin not in taken | set(named.values()) else _unique(name, taken | set(named.values()))
    flip = mathutils.Matrix.Diagonal((-1, 1, 1, 1))
    world = parts.rest_worlds(ps)
    made = []
    for i in chosen:
        p, held = {**ps[i], "name": named[ps[i]["name"]]}, ps[i]["parent"]
        p["parent"] = chosen.index(held) if held in chosen else -1
        if p["parent"] < 0 and held >= 0:
            p["held"] = ps[held]["name"]
        if mirror:
            above = world[held] if held >= 0 else mathutils.Matrix.Identity(4)
            rest = (flip @ above @ flip if held in chosen else above).inverted() @ flip @ world[i] @ flip
            level = flip @ world[i] @ flip if p["detached"] else rest
            p["rest_at"], p["rest_turn"] = list(rest.translation), list(level.to_euler("XYZ"))
            a, b, c, x, y, z = p["pose"]
            p["pose"] = [a, -b, -c, -x, y, z]
            p["lo"], p["hi"] = _mirrored_stops(p["lo"], p["hi"])
            p["centre"] = [-p["centre"][0]] + p["centre"][1:]
        made.append(p)
    inner = {ps[i]["name"] for i in chosen}
    other = lambda n: named.get(n) or (_swapped(n) if mirror and _swapped(n) in taken else None) or n
    found = convert.full({"controls": controls.write(arm, [ps[i]["name"] for i in chosen])})["controls"]
    ctl = [{**c, "piece": named[c["piece"]], "target": other(c["target"]), "pole": other(c["pole"]), "handles": [other(h) for h in c["handles"]]}
           for c in found if c["piece"] in inner]
    add(context, made, ctl)
    return [p["name"] for p in made]


class Mate(bpy.types.PropertyGroup):
    size: bpy.props.EnumProperty(name="Size", description="How much of the joint's faces the hardware takes: L looks best with room, S fits where space is tight", items=[("M", "M", ""), ("L", "L", ""), ("S", "S", "")], default="M")
    hidden: bpy.props.BoolProperty(name="Hidden", description="The joint has no hardware")


def register():
    bpy.utils.register_class(Mate)
    bpy.types.Bone.mech_mate = bpy.props.PointerProperty(type=Mate)
    bpy.types.Bone.mech_unit = bpy.props.EnumProperty(name="Unit", items=[(u, u.replace("_", " ").title(), "") for u in UNITS], default="BOX")
    bpy.types.Bone.mech_param = bpy.props.FloatProperty(name="Param", description="A wedge's or arc's taper, a cone's top radius, a pill ring's reach", min=0.0, max=1.0)


def unregister():
    del bpy.types.Bone.mech_param
    del bpy.types.Bone.mech_unit
    del bpy.types.Bone.mech_mate
    bpy.utils.unregister_class(Mate)
