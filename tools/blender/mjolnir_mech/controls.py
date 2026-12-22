"""A mech's controls are the constraints on its pose bones, one for one (mjolnir/mech/control.odin): IK, Spline IK, Copy
Rotation, Damped Track and Limit Distance, solved in the order the file lists them, which is the bones' order and each
bone's stack. A control's targets, poles and handles are bones of the same armature.

Blender's settings the engine has no meaning for are refused, not dropped: what the engine plays is what Blender shows.
A bone's Y axis is the piece's y, so the tip of an IK or Spline IK chain, the bone's tail, is the point (0, length, 0).
"""
import bpy

KINDS = ("IK", "SPLINE_IK", "COPY_ROTATION", "DAMPED_TRACK", "LIMIT_DISTANCE")
BONE = 0.1


class ControlError(Exception):
    pass


def of(pb):
    return [c for c in pb.constraints if c.type in KINDS and not c.mute]


def _expect(pb, c, **wants):
    for key, want in wants.items():
        if getattr(c, key) != want:
            raise ControlError(f"{pb.name}: a {c.type} constraint with {key} {getattr(c, key)}; the engine plays {key} {want}")


def _target(arm, pb, c, name="target"):
    t, sub = getattr(c, name), getattr(c, "subtarget" if name == "target" else "pole_subtarget")
    if t != arm or not sub:
        raise ControlError(f"{pb.name}: a {c.type} constraint's {name} must be a bone of the mech")
    return sub


def _chain(arm, pb, c):
    return c.chain_count or len(pb.parent_recursive) + 1


def _handles(arm, pb, c):
    curve = c.target
    if curve is None or curve.type != "CURVE":
        raise ControlError(f"{pb.name}: a Spline IK constraint needs a curve")
    hooks = [m for m in curve.modifiers if m.type == "HOOK"]
    if not hooks or any(m.object != arm or not m.subtarget for m in hooks):
        raise ControlError(f"{pb.name}: a Spline IK curve is hooked to a bone of the mech at each of its points, in order")
    return [m.subtarget for m in hooks]


def _tip(pb):
    return [0.0, pb.bone.length, 0.0]


def write(arm, names):
    """The controls of the bones `names`, parents first, as the file lists them."""
    out = []
    for name in names:
        pb = arm.pose.bones[name]
        for c in of(pb):
            record = {"kind": c.type, "piece": name, "weight": c.influence if c.influence < 1 else 0.0}
            if c.type == "IK":
                record |= {"target": _target(arm, pb, c), "chain": _chain(arm, pb, c), "tip": _tip(pb) if c.use_tail else [0.0] * 3}
                if c.pole_target is not None:
                    record["pole"] = _target(arm, pb, c, "pole_target")
            elif c.type == "SPLINE_IK":
                _expect(pb, c, y_scale_mode="BONE_ORIGINAL")
                record |= {"handles": _handles(arm, pb, c), "chain": _chain(arm, pb, c), "tip": _tip(pb)}
            elif c.type == "COPY_ROTATION":
                _expect(pb, c, owner_space="WORLD", target_space="WORLD", mix_mode="REPLACE", use_x=True, use_y=True, use_z=True, invert_x=False, invert_y=False, invert_z=False)
                record["target"] = _target(arm, pb, c)
            elif c.type == "DAMPED_TRACK":
                _expect(pb, c, track_axis="TRACK_Y")
                record["target"] = _target(arm, pb, c)
            else:
                _expect(pb, c, limit_mode="LIMITDIST_INSIDE", owner_space="WORLD", target_space="WORLD")
                record |= {"target": _target(arm, pb, c), "distance": c.distance}
            out.append(record)
    return out


def tips(controls):
    """The length each bone that a control reaches with is given: its tip, which lies along its y."""
    out = {}
    for c in controls:
        x, y, z = c["tip"]
        if any(c["tip"]):
            if abs(x) > 1e-5 or abs(z) > 1e-5 or y <= 0:
                raise ControlError(f"{c['piece']}: a tip {tuple(c['tip'])} off its y axis; a bone's tip is along its length")
            out[c["piece"]] = y
    return out


def _spline(arm, piece, handles):
    """A curve through the handle bones' rest heads (a Catmull-Rom spline as Beziers), hooked to them."""
    heads = [arm.data.bones[h].head_local.copy() for h in handles]
    curve = bpy.data.curves.new(f"{piece}.spline", "CURVE")
    curve.dimensions = "3D"
    spline = curve.splines.new("BEZIER")
    spline.bezier_points.add(len(heads) - 1)
    for i, point in enumerate(spline.bezier_points):
        before, after = heads[max(i - 1, 0)], heads[min(i + 1, len(heads) - 1)]
        slope = (after - before) / 6
        point.handle_left_type = point.handle_right_type = "FREE"
        point.co, point.handle_left, point.handle_right = heads[i], heads[i] - slope, heads[i] + slope
    obj = bpy.data.objects.new(f"{piece}.spline", curve)
    obj.hide_render = True
    for i, h in enumerate(handles):
        hook = obj.modifiers.new(h, "HOOK")
        hook.object, hook.subtarget, hook.center = arm, h, heads[i]
        hook.matrix_inverse = (arm.matrix_world @ arm.data.bones[h].matrix_local).inverted()
        hook.vertex_indices_set([3 * i, 3 * i + 1, 3 * i + 2])
    return obj


def read(arm, controls, collection):
    """Put `controls` on the bones of `arm`; a Spline IK's curve goes in `collection`."""
    for c in controls:
        pb = arm.pose.bones.get(c["piece"])
        if pb is None:
            raise ControlError(f"a control constrains {c['piece']!r}, which is not a piece")
        k = pb.constraints.new(c["kind"])
        k.influence = c["weight"] or 1.0
        if c["kind"] == "SPLINE_IK":
            curve = _spline(arm, c["piece"], c["handles"])
            collection.objects.link(curve)
            k.target, k.chain_count, k.y_scale_mode, k.xz_scale_mode, k.use_curve_radius = curve, c["chain"], "BONE_ORIGINAL", "NONE", False
            continue
        k.target, k.subtarget = arm, c["target"]
        if c["kind"] == "IK":
            k.chain_count, k.use_tail = c["chain"], any(c["tip"])
            if c["pole"]:
                k.pole_target, k.pole_subtarget = arm, c["pole"]
        elif c["kind"] == "LIMIT_DISTANCE":
            k.limit_mode, k.distance = "LIMITDIST_INSIDE", c["distance"]
