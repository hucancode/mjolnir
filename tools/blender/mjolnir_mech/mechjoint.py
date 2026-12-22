"""The hardware of a joint between two boxes: a port of mjolnir/mechjoint/joint.odin, which holds the rules.

A shape is (unit, local, child): `local` places and sizes the unit mesh in the frame of the half it rides.
"""
import math
from collections import namedtuple

import mathutils
from mathutils import Matrix, Vector

PLATE = 1 / 8
PADDING = 1 / 18
BALL = 0.5
CUP = 1.4
PIVOT_ONLY = 0.3
TOUCH = 1e-4
SIZE_BASE = {"M": 0.6, "L": 0.9, "S": 0.35}

Box = namedtuple("Box", "centre size round")
Half = namedtuple("Half", "box frame reach room size centre")
Cut = namedtuple("Cut", "unit at size turn", defaults=(0.0,))


def exit_of(box, fallback):
    d = [-c for c in box.centre]
    axis = 0
    for a in (1, 2):
        if abs(d[a]) * max(box.size[axis], 1e-6) > abs(d[axis]) * max(box.size[a], 1e-6):
            axis = a
    if axis == 0 and all(abs(v) < 1e-6 for v in d):
        axis = 1
    normal = [0.0] * 3
    normal[axis] = math.copysign(1.0, d[axis]) if abs(d[axis]) > 1e-6 else fallback
    return Vector(normal), axis


def half_of(box, fallback):
    y, axis = exit_of(box, fallback)
    x = Vector((0, 1, 0)) if axis == 0 else Vector((1, 0, 0))
    z = x.cross(y)
    reach = max(abs(box.centre[axis]) - box.size[axis] / 2, 0)
    at = -y * reach
    frame = Matrix([[x[i], y[i], z[i], at[i]] for i in range(3)] + [[0, 0, 0, 1]])
    plane = (0 if axis != 0 else 1, 2 if axis != 2 else 1)
    size = [box.size[plane[0]], box.size[axis], box.size[plane[1]]]
    room = [box.size[a] / 2 if abs(box.centre[a]) <= box.size[a] else 0.0 for a in plane]
    return Half(box, frame, reach, room, size, box.centre[plane[0]])


def _need(kind, parent):
    if kind == "HINGE":
        return PLATE + 1 / 4
    if kind == "BALL":
        return PLATE + (BALL * CUP / 2 if parent else BALL / 2)
    return PLATE if kind == "TURNTABLE" else 0.0


def _wanted(size, halves):
    return SIZE_BASE[size] * min(2 * max(r, 0) for h in halves for r in h.room)


def _place(at, size, turn):
    return Matrix.Translation(at) @ Matrix.Rotation(turn, 4, "Z") @ Matrix.Diagonal(Vector((*size, 1)))


def _put(out, h, k, cut, pivot=False):
    if min(cut.size) <= TOUCH:
        return
    out.append((cut.unit, h.frame @ _place(cut.at, cut.size, cut.turn), k == 1))


def _at_pivot(out, cut):
    out.append((cut.unit, _place(cut.at, cut.size, cut.turn), False))


def _plate(h, base, depth):
    t = PLATE * base
    if h.box.round:
        return Cut("CYLINDER", (0, t / 2, 0), (base, t, base))
    return Cut("BOX", (0, t / 2, 0), (base, t, depth))


def _across(length, width, up, along):
    return Cut("CYLINDER", (along, up, 0), (width, length, width), -math.pi / 2)


def _shaft(width, start, end):
    return Cut("CYLINDER", (0, (start + end) / 2, 0), (width, end - start, width))


def _posts(halves, width, out):
    for k, h in enumerate(halves):
        _put(out, h, k, _shaft(width, 0, h.reach))


def _hinge(halves, base, fit, bare, out):
    along = min(2 * max(h.room[0], 0) for h in halves)
    if bare:
        _at_pivot(out, _across(along, base / 4, 0, 0))
        _posts(halves, base / 4, out)
        return
    b = fit
    g, d, t = PADDING * b, b / 2, PLATE * b
    _at_pivot(out, _across(b, b / 4, 0, 0))
    for k, h in enumerate(halves):
        run = h.reach - t
        _put(out, h, k, _plate(h, b, d))
        if k == 0:
            for side in (-1, 1):
                _put(out, h, k, Cut("BOX", (side * 3 * b / 8, t + run / 2, 0), (b / 4, run, d)))
                _put(out, h, k, _across(b / 4, d, h.reach, side * 3 * b / 8))
        else:
            _put(out, h, k, Cut("BOX", (0, t + run / 2, 0), (b / 2 - 2 * g, run, d)))
            _put(out, h, k, _across(b / 2 - 2 * g, d, h.reach, 0))


def _ball(halves, base, fit, bare, out):
    if bare:
        _at_pivot(out, Cut("SPHERE", (0, 0, 0), (base * BALL,) * 3))
        _posts(halves, base / 4, out)
        return
    b = fit
    size = b * BALL
    cup = size * CUP
    for k, h in enumerate(halves):
        _put(out, h, k, _plate(h, b, b))
        _put(out, h, k, _shaft(b / 4, PLATE * b, h.reach - (cup if k == 0 else size) / 2))
        if k == 0:
            _put(out, h, k, Cut("BOWL", (0, h.reach, 0), (cup,) * 3))
        else:
            _put(out, h, k, Cut("SPHERE", (0, h.reach, 0), (size,) * 3))


def _turntable(halves, base, fit, bare, out):
    if bare:
        _posts(halves, base / 4, out)
        return
    for k, h in enumerate(halves):
        _put(out, h, k, _plate(h, fit, fit))
        _put(out, h, k, _shaft(fit / 2 if h.box.round else fit / 4, PLATE * fit, h.reach))


def _rail(halves, base, out):
    parent, child = halves
    _put(out, parent, 0, Cut("BOX", (parent.centre, parent.reach / 2, 0), (parent.size[0], parent.reach, base / 3)))
    _put(out, child, 1, Cut("BOX", (0, child.reach / 2, 0), (base / 2, child.reach, base)))


def joint_make(kind, size, parent, child):
    """The shapes of a joint of `kind` ("HINGE", "BALL", "TURNTABLE", "RAIL") and `size` ("L", "M", "S") between boxes
    `parent` and `child`, each in the frame of its half; none where a face leaves the pivot nothing to stand on."""
    halves = (half_of(parent, 1.0), half_of(child, -1.0))
    base = _wanted(size, halves)
    out = []
    if base <= TOUCH:
        return out
    fit = base
    for k, h in enumerate(halves):
        r = _need(kind, k == 0)
        if r > 0:
            fit = min(fit, h.reach / r)
    bare = fit < PIVOT_ONLY * base
    if kind == "RAIL":
        _rail(halves, fit, out)
    else:
        {"HINGE": _hinge, "BALL": _ball, "TURNTABLE": _turntable}[kind](halves, base, fit, bare, out)
    return out
