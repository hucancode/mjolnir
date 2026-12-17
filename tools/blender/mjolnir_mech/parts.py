"""Mech parts in Blender: a part is an armature with the nodes riding it, standing on its origin with +Z out of the
surface it stands on. `extract` copies a subtree of the mech into a part, `bolt` moves a part onto the mech, and
`mirror_nodes` gives the nodes of a mirrored bone side their mirror."""
import bpy
import mathutils

from . import rig_io

PLUG_TURN = mathutils.Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))


MAX_HITS = 16


class PartError(Exception):
    pass


def subtree(arm, root):
    """Names of `root` and every bone under it, each after its parent."""
    out = []

    def walk(b):
        out.append(b.name)
        for c in b.children:
            walk(c)

    walk(arm.data.bones[root])
    return out


def seated(arm, bone):
    """Where bone `bone` of `arm` sits (armature space) with its own channels at zero: at its rest in its parent as the
    parent stands posed."""
    b = arm.data.bones[bone]
    if b.parent is None:
        return b.matrix_local
    return arm.pose.bones[b.parent.name].matrix @ b.parent.matrix_local.inverted() @ b.matrix_local


def plug_frame(arm, root):
    """The world frame a part of bone `root` stands in: at the bone's head, +Z the way the bone's +Y does not point (a
    part's bone runs up toward what holds it, so +Z leaves the surface it is bolted to)."""
    return arm.matrix_world @ seated(arm, root) @ PLUG_TURN


def nodes_on(arm, names):
    return [o for o in rig_io.nodes(arm) if o.parent_bone in names]


def _copy_properties(src, dst):
    for p in src.bl_rna.properties:
        if not p.is_readonly and p.identifier not in {"name", "type", "is_valid"}:
            setattr(dst, p.identifier, getattr(src, p.identifier))


def _copy_bones(src, names, dst, rename, parent, root_rest):
    """Edit bones of `names` (a subtree of `src`, parents first) added to `dst`, the first resting at `root_rest` (dst's
    space) under bone `parent` of dst (None for no parent), the rest as they rest to it."""
    inside = root_rest @ src.data.bones[names[0]].matrix_local.inverted()
    bpy.context.view_layer.objects.active = dst
    bpy.ops.object.mode_set(mode="EDIT")
    for k, n in enumerate(names):
        b = src.data.bones[n]
        e = dst.data.edit_bones.new(rename(n))
        e.head, e.tail = (0, 0, 0), (0, b.length, 0)
        e.matrix = inside @ b.matrix_local
        e.use_deform = False
        under = parent if k == 0 else rename(b.parent.name)
        if under is not None:
            e.parent = dst.data.edit_bones[under]
    bpy.ops.object.mode_set(mode="OBJECT")
    for n in names:
        a, b = src.pose.bones[n], dst.pose.bones[rename(n)]
        b.rotation_mode = a.rotation_mode
        b.lock_rotation, b.lock_location, b.lock_scale = a.lock_rotation, a.lock_location, a.lock_scale
        b.mjolnir_base = a.mjolnir_base
        b.rotation_euler, b.location = a.mjolnir_base[:3], a.mjolnir_base[3:]
        for c in a.constraints:
            _copy_properties(c, b.constraints.new(c.type))


def _copy_drivers(src, names, dst, rename):
    """The drivers of `src` that read and set only channels of bones `names`, onto `dst`'s renamed bones."""
    held = set(names)

    def inside(path):
        m = rig_io.VARIABLE.match(path)
        return m and m.group(1) in held

    def renamed(path):
        m = rig_io.VARIABLE.match(path)
        return f'pose.bones["{rename(m.group(1))}"].{m.group(2)}[{m.group(3)}]'

    for fc in src.animation_data.drivers if src.animation_data else ():
        target = f"{fc.data_path}[{fc.array_index}]"
        reads = [v.targets[0].data_path for v in fc.driver.variables]
        if not (inside(target) and all(inside(p) for p in reads)):
            continue
        made = dst.driver_add(renamed(target).rsplit("[", 1)[0], fc.array_index).driver
        made.type = "SCRIPTED"
        for v in fc.driver.variables:
            var = made.variables.new()
            var.name, var.type = v.name, "SINGLE_PROP"
            var.targets[0].id, var.targets[0].data_path = dst, renamed(v.targets[0].data_path)
        made.expression = fc.driver.expression


def _ride(node, arm, bone, world):
    """Make `node` ride bone `bone` of `arm`, standing at `world` (shear, and a reflection, kept in its parent inverse)."""
    node.parent, node.parent_type, node.parent_bone = arm, "BONE", bone
    holder = arm.matrix_world @ arm.pose.bones[bone].matrix @ mathutils.Matrix.Translation((0, arm.data.bones[bone].length, 0))
    node.matrix_parent_inverse = holder.inverted() @ world @ node.matrix_basis.inverted()


def _node_copy(o, coll):
    node = o.copy()
    node.mjolnir_node.unit, node.mjolnir_node.param, node.mjolnir_node.glow = o.mjolnir_node.unit, o.mjolnir_node.param, o.mjolnir_node.glow
    coll.objects.link(node)
    return node


def _copy_nodes(src, names, dst, rename, coll, move):
    """The nodes riding bones `names` of `src` riding their renamed bones of `dst` instead (move) or as well (copies, in
    collection `coll`), where they are."""
    for o in nodes_on(src, set(names)):
        world, bone = o.matrix_world.copy(), rename(o.parent_bone)
        node = o if move else _node_copy(o, coll)
        if move:
            for c in o.users_collection:
                c.objects.unlink(o)
            coll.objects.link(o)
        _ride(node, dst, bone, world)


def extract(context, arm, root, name):
    """A copy of bone `root` of mech armature `arm`, the bones under it and their nodes, in a collection `name` of its own
    standing in the bone's plug frame."""
    names = subtree(arm, root)
    coll = bpy.data.collections.new(name)
    context.scene.collection.children.link(coll)
    part = bpy.data.objects.new(name, bpy.data.armatures.new(name))
    coll.objects.link(part)
    part.matrix_world = plug_frame(arm, root)
    context.view_layer.update()
    keep = lambda n: n
    _copy_bones(arm, names, part, keep, None, PLUG_TURN.inverted())
    _copy_drivers(arm, names, part, keep)
    context.view_layer.update()
    _copy_nodes(arm, names, part, keep, coll, move=False)
    return part


def bolt(context, mech, part, prefix):
    """Move part armature `part`, its bones named under `prefix`, its drivers and its nodes onto the mech armature `mech`,
    the first bone under the node bone the part's origin stands on."""
    names = subtree(part, next(b.name for b in part.data.bones if b.parent is None))
    target = stands_on(context, mech, part)
    rename = lambda n: f"{prefix}.{n}"
    taken = [rename(n) for n in names if rename(n) in mech.data.bones]
    if taken:
        raise PartError(f"the mech has bones named {', '.join(taken)} already")
    root = part.data.bones[names[0]]
    held = mech.pose.bones[target].matrix.inverted() @ mech.matrix_world.inverted() @ part.matrix_world @ root.matrix_local
    _copy_bones(part, names, mech, rename, target, mech.data.bones[target].matrix_local @ held)
    _copy_drivers(part, names, mech, rename)
    context.view_layer.update()
    _copy_nodes(part, names, mech, rename, rig_io.collection(context.scene), move=True)
    held = list(part.users_collection)
    bpy.data.objects.remove(part)
    for c in held:
        if not c.objects and c is not rig_io.collection(context.scene):
            bpy.data.collections.remove(c)
    return target


def stands_on(context, mech, part):
    """The bone carrying the node that `part`'s origin stands on: where a ray from its origin, down its -Z, first hits a
    node of the mech."""
    hidden = [h for h in (part, *part.children) if not h.hide_viewport]
    for h in hidden:
        h.hide_viewport = True
    context.view_layer.update()
    up = part.matrix_world.col[2].xyz.normalized()
    at, found = part.matrix_world.translation + up * 1e-3, None
    try:
        depsgraph = context.evaluated_depsgraph_get()
        for _ in range(MAX_HITS):
            hit, point, _, _, o, _ = context.scene.ray_cast(depsgraph, at, -up)
            if not hit:
                break
            if o.parent == mech and o.parent_type == "BONE":
                found = o.parent_bone
                break
            at = point - up * 1e-4
    finally:
        for h in hidden:
            h.hide_viewport = False
    if found is None:
        raise PartError(f"{part.name} stands on no node of the mech: put its origin on a node's surface, +Z out")
    return found


def mirror_nodes(context, mech):
    """Copy the nodes of every bone to the bone that bone's name flips to (`.L` to `.R`), reflected across the armature's
    x, onto each flipped bone that has none; how many nodes it made."""
    plane = mech.matrix_world @ mathutils.Matrix.Diagonal((-1, 1, 1, 1)) @ mech.matrix_world.inverted()
    done = 0
    for bone in [b.name for b in mech.data.bones]:
        other = bpy.utils.flip_name(bone)
        if other == bone or other not in mech.data.bones or nodes_on(mech, {other}):
            continue
        for o in nodes_on(mech, {bone}):
            node = _node_copy(o, rig_io.collection(context.scene))
            _ride(node, mech, other, plane @ o.matrix_world)
            done += 1
    return done
