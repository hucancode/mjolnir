"""The hardware of each joint as boxes, to show an artist what the engine will build at load.

Every rule is the engine's (mjolnir/mech/mate.odin): a joint's fittings by the turns it leaves unlocked and the room between look and
pivot, and each fitting's shapes in the frame of its half. Cylinders and spheres are shown as their bounding boxes.
"""
from collections import namedtuple

import mathutils

from . import convert, pieces

Fit = namedtuple("Fit", "base padding reach width disc hinged")
# the fittings of the parent's and the child's half, by how the joint swivels and by whether there is room
HINGE = (("PIN", "NONE"), ("CLEVIS", "TANG"))
TURNTABLE = (("STEM", "STEM"),) * 2
SPHERICAL = (("NONE", "ORB"), ("SOCKET", "BALL"))
ROOM = 1e-4
CUP_OF_BALL = 1.4
ROUND = ("CYLINDER", "HALF_CYLINDER", "CONE", "SPHERE", "PILL_RING")


BASE_OF_SIDE = 0.9
BASE_OF_ROOM = 2
PADDING_OF_BASE = 1 / 18


def _sizes(o, box, face, room):
    """The base and padding of the plates: the mate's own, else nine tenths of the shorter side, at most twice the room (where
    there is any); a padding never leaves the tang less than nothing."""
    n = face // 2
    side = min(box[1][(n + 1) % 3], box[1][(n + 2) % 3])
    base = o.mech_mate.base if o.mech_mate.base > 0 else min(BASE_OF_SIDE * side, BASE_OF_ROOM * room if room > 0 else float("inf"))
    return base, min(o.mech_mate.padding if o.mech_mate.padding > 0 else PADDING_OF_BASE * base, base / 4)


def _reach(look, f, pivot):
    centre, size = look
    n = f // 2
    s = 1 if f % 2 == 0 else -1
    return (pivot[n] - (centre[n] + s * size[n] / 2)) * s


def _span(box, direction):
    return sum(abs(d) * s for d, s in zip(direction, box[1]))


def _thickness(fit):
    return fit.base / 3 if fit.disc and not fit.hinged else fit.base / 8


def _unit(a):
    v = mathutils.Vector()
    v[a] = 1
    return v


def _cut(at, size, turned=False):
    """A shape's centre and box in its half's frame; a cylinder lying across the hinge is a box turned on its side."""
    return at, (size[1], size[0], size[2]) if turned else size


def _plate(fit, depth):
    t = _thickness(fit)
    return _cut((0, t / 2, 0), (fit.base, t, fit.base if fit.disc else depth))


def _sphere(f):
    ball = f.base if f.disc else f.base / 2
    return _cut((0, f.reach, 0), (ball,) * 3)


def _cuts(fitting, f):
    """The shapes of a half made of `fitting`: (centre, size) in the half's frame, x along the hinge, y out of the part's face."""
    b, g, d = f.base, f.padding, f.base / 2
    t = _thickness(f)
    run = f.reach - t
    def stem_to(top):
        return [_cut((0, t + (top - t) / 2, 0), (b / 4, top - t, b / 4))] if top > t else []
    if fitting == "PIN":
        return [_cut((0, f.reach, 0), (b / 4, f.width, b / 4), True)] if f.width > 0 else []
    if fitting == "STEM":
        width = b if f.disc else b / 4
        return [_cut((0, f.reach / 2, 0), (width, f.reach, width))] if f.reach > 0 else []
    if fitting == "CLEVIS":
        lugs = [c for side in (-1, 1) for c in (_cut((side * 3 * b / 8, t + run / 2, 0), (b / 4, run, d)), _cut((side * 3 * b / 8, f.reach, 0), (d, b / 4, d), True))]
        return [_plate(f, d)] + lugs + [_cut((0, f.reach, 0), (b / 4, b + b / 4, b / 4), True)]
    if fitting == "TANG":
        return [_plate(f, d), _cut((0, t + run / 2, 0), (b / 2 - 2 * g, run, d)), _cut((0, f.reach, 0), (d, b / 2 - 2 * g, d), True)]
    if fitting == "BALL":
        return [_plate(f, b), _sphere(f)] + stem_to(f.reach - _sphere(f)[1][0] / 2)
    if fitting == "SOCKET":
        cup = _sphere(f)[1][0] * CUP_OF_BALL
        return [_plate(f, b), _cut((0, f.reach, 0), (cup,) * 3)] + stem_to(f.reach - cup / 2)
    if fitting == "PLATE":
        return [_plate(f, b)]
    if fitting == "ORB":
        return [_cut((0, f.reach, 0), (b / 2,) * 3)]
    return []


def _along(v, face):
    """The direction of `v` within the plane of `face`; where `v` is along its normal, the plane's first axis."""
    normal = _unit(face // 2) * (1 if face % 2 == 0 else -1)
    flat = v - normal * v.dot(normal)
    return flat.normalized() if flat.length_squared > 1e-8 else _unit((face // 2 + 1) % 3)


def _middle(look, at):
    return sum((p - c) ** 2 for p, c in zip(at, look[0])) < 1e-8


def _hang(o, parts, by_name):
    """The object the joint of `o` stands on above it (the piece it hangs from if that has a look, else its part's head), and
    the joint's placement in it."""
    q = o.parent
    own = any(pieces.look(q)[1])
    return (q if own else by_name[parts.head[q.name]]), (mathutils.Matrix.Identity(4) if own else parts.rest[q.name]) @ convert.engine_frame(o.matrix_parent_inverse)


def _joint(o, parts, by_name):
    """Each half of the joint of `o` with its parent, the parent's then the child's: the object it stands on, its axes and
    frame, its fit and its fitting. Where the pivot is the middle of the part it hangs from, the parent's half stands on the
    nearest part above that it is not the middle of."""
    holder, placed = _hang(o, parts, by_name)
    centred = [_middle(parts.look[holder.name], placed.translation), _middle(parts.look[o.name], [0.0] * 3)]
    while _middle(parts.look[holder.name], placed.translation) and holder.parent in by_name.values():
        holder, above = _hang(holder, parts, by_name)
        placed = above @ placed
    holders, pivots = (holder, o), (list(placed.translation), [0.0] * 3)
    looks = (parts.look[holder.name], parts.look[o.name])
    faces = (pieces.face_exit(looks[0], pivots[0]), pieces.face_exit(looks[1], pivots[1]))
    turns = pieces.freedom(o)[:3]
    outs = [_unit(f // 2) * (1 if f % 2 == 0 else -1) for f in faces]
    normal = max(range(3), key=lambda a: abs((placed.to_3x3() @ _unit(a)).dot(outs[0]))) if centred[1] else faces[1] // 2
    first, second = (normal + 1) % 3, (normal + 2) % 3
    hinge = _unit(second if turns[second] and not turns[first] else first)
    axes = (_along(placed.to_3x3() @ hinge, faces[0]), hinge)
    across = (_span(looks[0], axes[0]), _span(looks[1], axes[1]))
    width = min(across[0] or across[1], across[1] or across[0])
    reach = [_reach(look, f, at) for look, f, at in zip(looks, faces, pivots)]
    base, padding = _sizes(o, looks[1], faces[1], min(reach))
    disc = o.mech_unit in ROUND or o.mech_mate.disc
    swivel = SPHERICAL if sum(turns) > 1 else TURNTABLE if turns[normal] else HINGE
    fits = [Fit(base, padding, r, width, disc, swivel is HINGE) for r in reach]
    roomy = all(fit.reach - _thickness(fit) > ROOM for fit in fits)
    fittings = ["NONE" if o.mech_mate.hidden or _middle(look, at) else "PLATE" if f == "STEM" and centred[1 - k] else f
                for k, (look, at, f) in enumerate(zip(looks, pivots, swivel[int(roomy)]))]
    return [(h, axis, y, mathutils.Vector(at) - y * fit.reach, fit, fitting)
            for h, y, at, axis, fit, fitting in zip(holders, outs, pivots, axes, fits, fittings)]


def boxes(o, mine, parts):
    """The corners of every box of both halves of the joint of object `o` with its parent, a piece of `mine` (their parts,
    pieces.parts), in world space, Blender's axes."""
    q = o.parent
    if q is None or q not in mine or not any(pieces.freedom(o)[:3]):
        return []
    out = []
    for part, x, y, at, fit, fitting in _joint(o, parts, {m.name: m for m in mine}):
        z = x.cross(y)
        for centre, size in _cuts(fitting, fit):
            corners = [at + x * (centre[0] + i * size[0] / 2) + y * (centre[1] + j * size[1] / 2) + z * (centre[2] + k * size[2] / 2)
                       for i in (-1, 1) for j in (-1, 1) for k in (-1, 1)]
            out.append([part.matrix_world @ mathutils.Vector(convert.blender_vector(c)) for c in corners])
    return out
