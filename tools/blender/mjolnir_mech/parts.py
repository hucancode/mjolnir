"""The rigid parts of a mech as the engine finds them (mjolnir/mech/mate.odin, rig_parts), from the pieces of a file.

A piece with an unlocked axis or no holder heads the pieces welded under it. Per piece by name: its head, its placement in
its head's frame, and for a head its look (centre, size) in the piece's axes: the head's own, else the box around the looks
welded to it; a head with no look at all is a link, a slab across the middle of its run to the pivot of each child, as wide as
the part that child carries.
"""
from collections import namedtuple

import mathutils

Parts = namedtuple("Parts", "head rest look")


def freedom(p):
    """The six axes (turns, then slides) piece `p` may move on."""
    return [bool(p["free"] >> a & 1) for a in range(6)]


def look(p):
    return p["centre"], p["size"]


def rest_matrix(p):
    return mathutils.Matrix.Translation(p["rest_at"]) @ mathutils.Euler(p["rest_turn"], "XYZ").to_matrix().to_4x4()


def local_matrix(p):
    """Where piece `p` stands in its holder as posed: its rest, then its slides, then its turns."""
    slide = mathutils.Matrix.Translation(p["pose"][3:])
    return rest_matrix(p) @ slide @ mathutils.Euler(p["pose"][:3], p["order"]).to_matrix().to_4x4()


def rest_worlds(ps):
    """Where each piece stands at rest, in the engine's frame: a detached piece at its holder's pivot for it, turned as its
    rest_turn from the root's axes."""
    out = []
    for p in ps:
        above = out[p["parent"]] if p["parent"] >= 0 else mathutils.Matrix.Identity(4)
        if p["detached"]:
            out.append(mathutils.Matrix.Translation((above @ mathutils.Matrix.Translation(p["rest_at"])).translation) @ mathutils.Euler(p["rest_turn"], "XYZ").to_matrix().to_4x4())
        else:
            out.append(above @ rest_matrix(p))
    return out


def parts(ps):
    by_name = {p["name"]: p for p in ps}
    holder = lambda p: ps[p["parent"]] if p["parent"] >= 0 else None
    head, rest, low, high = {}, {}, {}, {}
    for p in ps:
        q = holder(p)
        welded = q is not None and not any(freedom(p)) and not p["detached"]
        head[p["name"]] = head[q["name"]] if welded else p["name"]
        rest[p["name"]] = rest[q["name"]] @ local_matrix(p) if welded else mathutils.Matrix.Identity(4)
        centre, size = look(p)
        if any(size) and (head[p["name"]] == p["name"] or not any(look(by_name[head[p["name"]]])[1])):
            lo, hi = low.setdefault(head[p["name"]], [float("inf")] * 3), high.setdefault(head[p["name"]], [-float("inf")] * 3)
            for i in range(8):
                corner = rest[p["name"]] @ mathutils.Vector([c + s * (0.5 if i >> k & 1 else -0.5) for k, (c, s) in enumerate(zip(centre, size))])
                for a in range(3):
                    lo[a], hi[a] = min(lo[a], corner[a]), max(hi[a], corner[a])
    looks, carry = {}, {}
    for p in reversed([p for p in ps if head[p["name"]] == p["name"]]):
        name = p["name"]
        lookless = name not in low
        lo = [float("inf")] * 3 if lookless else low[name]
        hi = [-float("inf")] * 3 if lookless else high[name]
        carry[name] = [b - a for a, b in zip(lo, hi)]
        run_lo, run_hi = [0.0] * 3, [0.0] * 3
        for c in ps:
            q = holder(c)
            if not lookless or q is None or head[q["name"]] != name:
                continue
            placed = rest[q["name"]] @ rest_matrix(c)
            pivot = placed.translation
            along = max(range(3), key=lambda a: abs(pivot[a]))
            for a in range(3):
                wide = sum(abs(placed[a][k]) * carry[c["name"]][k] for k in range(3)) if head[c["name"]] == c["name"] and a != along else 0.0
                middle = pivot[a] / 2 if a == along else pivot[a]
                lo[a], hi[a] = min(lo[a], middle - wide / 2), max(hi[a], middle + wide / 2)
                run_lo[a], run_hi[a] = min(run_lo[a], min(0.0, pivot[a]) - wide / 2), max(run_hi[a], max(0.0, pivot[a]) + wide / 2)
        if lookless:
            carry[name] = [b - a for a, b in zip(run_lo, run_hi)]
        if lo[0] > hi[0]:
            lo, hi = [0.0] * 3, [0.0] * 3
        looks[name] = [(a + b) / 2 for a, b in zip(lo, hi)], [b - a for a, b in zip(lo, hi)]
    for p in ps:
        if head[p["name"]] != p["name"] and any(look(p)[1]):
            looks[p["name"]] = look(p)
    return Parts(head, rest, looks)


def face_exit(box, at):
    """The face (PX NX PY NY PZ NZ as 0..5) of `box` (centre, size) that a line from its centre to `at` leaves by."""
    centre, size = box
    d = [p - c for p, c in zip(at, centre)]
    far = 0
    for a in (1, 2):
        if abs(d[a]) * max(size[far], 1e-6) > abs(d[far]) * max(size[a], 1e-6):
            far = a
    return 2 * far + (1 if d[far] < 0 else 0)
