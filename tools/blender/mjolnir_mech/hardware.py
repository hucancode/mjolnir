"""The hardware of each joint as boxes, to show an artist what the engine will build at load.

The joint's kind, halves and frames are the engine's (mjolnir/mech/mate.odin, joint_of and joint_dress); the shapes are
mechjoint's. Cylinders and spheres are shown as their bounding boxes.
"""
import mathutils

from . import mechjoint, parts as pt

ROUND = ("CYLINDER", "HALF_CYLINDER", "CONE", "SPHERE", "PILL_RING")


def _unit(a):
    v = mathutils.Vector()
    v[a] = 1
    return v


def _normal(face):
    return _unit(face // 2) * (1 if face % 2 == 0 else -1)


def _toward(v):
    far = max(range(3), key=lambda a: abs(v[a]))
    return 2 * far + (1 if v[far] < 0 else 0)


def _along(v, face):
    """The direction of `v` within the plane of `face`; where `v` is along its normal, the plane's first axis."""
    normal = _normal(face)
    flat = v - normal * v.dot(normal)
    return flat.normalized() if flat.length_squared > 1e-8 else _unit((face // 2 + 1) % 3)


def _perpendicular(v, axis):
    flat = v - axis * v.dot(axis)
    if flat.length_squared > 1e-8:
        return flat.normalized()
    return axis.cross(mathutils.Vector((0, 1, 0)) if abs(axis.y) < 0.9 else mathutils.Vector((1, 0, 0))).normalized()


def _frame(x, y, at):
    z = x.cross(y)
    m = mathutils.Matrix([[x[i], y[i], z[i], at[i]] for i in range(3)] + [[0, 0, 0, 1]])
    return m


def _middle(look, at):
    return sum((p - c) ** 2 for p, c in zip(at, look[0])) < 1e-8


def _hang(ps, pr, i):
    """The piece the joint of piece `i` stands on above it (the piece it hangs from if that has a look, else its part's head),
    and the joint's placement in it."""
    p = ps[i]
    q = ps[p["parent"]]
    own = any(q["size"])
    holder = p["parent"] if own else next(k for k, r in enumerate(ps) if r["name"] == pr.head[q["name"]])
    return holder, (mathutils.Matrix.Identity(4) if own else pr.rest[q["name"]]) @ pt.rest_matrix(p)


def _box_in(m, look, round_):
    centre, size = look
    corners = [m @ mathutils.Vector([c + s * k * 0.5 for c, s, k in zip(centre, size, (i, j, l))]) for i in (-1, 1) for j in (-1, 1) for l in (-1, 1)]
    low = [min(c[a] for c in corners) for a in range(3)]
    high = [max(c[a] for c in corners) for a in range(3)]
    return mechjoint.Box([(l + h) / 2 for l, h in zip(low, high)], [h - l for l, h in zip(low, high)], round_)


def _hub(ps, pr, i, parent_box):
    """The disc a child with no look of its own stands on: as wide as the part it carries, as far beyond the pivot as the
    parent's face is before it."""
    reach = max(abs(parent_box.centre[1]) - parent_box.size[1] / 2, 0.0)
    width = 4 * reach
    for k, q in enumerate(ps):
        if q["parent"] == i:
            size = pr.look[pr.head[q["name"]]][1]
            width = min(size[0], size[2]) if min(size[0], size[2]) > 0 else max(size[0], size[2])
            break
    return mechjoint.Box([0.0, reach + width / 16, 0.0], [width, width / 8, width], True)


def _joint(ps, pr, i):
    """The shapes of the joint of piece `i` with its parent as (holder piece, shape local in its frame) pairs, the engine's way:
    the parent's half stands on the nearest part above that the pivot is not the middle of."""
    p = ps[i]
    holder, placed = _hang(ps, pr, i)
    free = pt.freedom(p)
    turns = list(free[:3])
    centred = [_middle(pr.look[ps[holder]["name"]], placed.translation), _middle(pr.look[p["name"]], [0.0] * 3)]
    while _middle(pr.look[ps[holder]["name"]], placed.translation) and ps[holder]["parent"] >= 0:
        holder, above = _hang(ps, pr, holder)
        placed = above @ placed
    looks = (pr.look[ps[holder]["name"]], pr.look[p["name"]])
    if _middle(looks[0], placed.translation):
        return []
    parent_face = pt.face_exit(looks[0], placed.translation)
    kid_face = _toward(placed.to_3x3().inverted() @ _normal(parent_face)) if centred[1] else pt.face_exit(looks[1], [0.0] * 3)
    normal = kid_face // 2
    first, second = (normal + 1) % 3, (normal + 2) % 3
    hinge = second if free[second] and not free[first] else first
    if sum(turns) > 1:
        kind, direction = "BALL", _unit(hinge)
    elif not any(turns):
        kind, direction = "RAIL", _unit(free[3:].index(True))
    else:
        kind, direction = "TURNTABLE" if turns[normal] else "HINGE", _unit(hinge)
    held = _frame(_along(placed.to_3x3() @ direction, parent_face), _normal(parent_face), placed.translation)
    own = _frame(direction, _perpendicular(_normal(kid_face), direction), mathutils.Vector())
    round_ = p["unit"] in ROUND
    parent_box = _box_in(held.inverted(), looks[0], round_)
    kid_box = _hub(ps, pr, i, parent_box) if centred[1] else _box_in(own.inverted(), looks[1], round_)
    shapes = mechjoint.joint_make(kind, p["mate"]["size"], parent_box, kid_box)
    return [((i, own @ local) if child else (holder, held @ local)) for _unit_name, local, child in shapes if not (child and centred[1])]


def steered(ps, ctl):
    """The indices of the pieces that are no joint of the mechanism, as the engine takes them (mech.rig_steered): what a
    control aims at, curves through, bends toward or holds within reach of something, and what has nothing drawn from it."""
    index = {p["name"]: i for i, p in enumerate(ps)}
    out = set()
    for c in ctl:
        out |= {index[n] for n in [c["target"], c["pole"], *c["handles"]] if n}
        if c["kind"] == "LIMIT_DISTANCE":
            out.add(index[c["piece"]])
    drawn = [any(v != 0 for v in p["size"]) for p in ps]
    for i in reversed(range(len(ps))):
        if ps[i]["parent"] >= 0:
            drawn[ps[i]["parent"]] |= drawn[i]
    return out | {i for i, d in enumerate(drawn) if not d}


def boxes(ps, pr, i, steered):
    """The corners of every box of both halves of the joint of piece `i` with its parent, as (the piece it stands on, the 8
    corners in that piece's frame); none for a piece in `steered`."""
    p = ps[i]
    if i in steered or p["parent"] < 0 or p["detached"] or not any(pt.freedom(p)) or p["mate"]["hidden"]:
        return []
    return [(ps[holder]["name"], [local @ mathutils.Vector((a * 0.5, b * 0.5, c * 0.5)) for a in (-1, 1) for b in (-1, 1) for c in (-1, 1)])
            for holder, local in _joint(ps, pr, i)]
