package mechjoint

import "core:math"
import "core:math/linalg"

Mat :: matrix[4, 4]f32

// Kind is how a joint moves: a hinge turns about x, a ball about every axis through the pivot, a turntable about y, a rail
// slides along x.
Kind :: enum u8 {
  HINGE,
  BALL,
  TURNTABLE,
  RAIL,
}

// Size is how much of the parts' faces the hardware takes: L the most, which wants the room to look its best, S the least,
// which fits where space is tight. A matter of taste, never of correctness: every size is valid wherever any is.
Size :: enum u8 {
  M,
  L,
  S,
}

// SIZE_BASE is the width of a size's plates as a share of the narrower face it stands on.
SIZE_BASE := [Size]f32 {
  .M = 0.6,
  .L = 0.9,
  .S = 0.35,
}

// Box is a part's look in the frame of its half of the joint: where its middle is and how big it is along x, y and z. `round` makes the plates
// discs.
Box :: struct {
  centre, size: [3]f32,
  round:        bool,
}

// Shape is a piece of hardware: unit mesh `unit` shaped by `param`, placed (and sized) by `local` in the frame of the child's
// half where it rides the child, else the parent's. A `pivot` shape marks the pivot itself (a pin, a ball, an orb) and passes through or nests in
// the other side's shapes; every other shape keeps clear of them as the joint moves.
Shape :: struct {
  unit:  Unit,
  param: f32,
  local: Mat,
  child: bool,
  pivot: bool,
}

// Each half of a joint is in a frame of its own: the origin is the pivot; a hinge turns and a rail slides along x, a turntable
// turns about y, the same in both, and whatever the halves turn about it from one another is of no account. Its box stands on
// the face the pivot lies out of, so the two may lie on opposite sides of the pivot or round a corner of it. A shape rides
// the half it is on and is placed in that half's frame.
//
// The hardware stands on the face each box offers the pivot, centred under it, and is never wider than the face. Its plates are
// `SIZE_BASE` of the narrower face, shrunk to what the room between the faces and the pivot holds; a hinge, ball or turntable
// with room for hardly any is just a pin, an orb or a stem through the pivot, held to each face that has any room.

// PLATE is a plate's thickness as a share of its base.
PLATE :: 1.0 / 8
// PADDING is the play between a clevis and its tang, as a share of the base.
PADDING :: 1.0 / 60
// PRONG is the width of each prong of a clevis, as a share of the base.
PRONG :: 1.0 / 10
// BALL is the diameter of a ball as a share of the base, CUP the cup's over the ball's.
BALL :: 0.5
CUP :: 1.4
// PIVOT_ONLY is the share of the wanted base below which the room is too tight for plates and a hinge or ball is bare.
PIVOT_ONLY :: 0.3
// TOUCH is how near two shapes count as touching.
TOUCH :: 1e-4

// Half is one side of a joint: its box, `frame` the placement of its face under the pivot (y out of the face toward the pivot,
// x along the joint's x), `reach` the room between the face and the pivot, `room` what the face leaves around the pivot along
// x and z (half the face's width, wherever the pivot lies on it), and the box's `size` along those axes, `centre` along x.
@(private = "file")
Half :: struct {
  box:    Box,
  frame:  Mat,
  reach:  f32,
  room:   [2]f32,
  size:   [3]f32,
  centre: f32,
}

// exit is the face of `box` the pivot lies out of: the direction from the box to the pivot, along an axis. A pivot at the
// middle of the box is out of the face `fallback` points along y.
@(private)
exit :: proc(box: Box, fallback: f32) -> (normal: [3]f32, axis: int) {
  d := -box.centre
  for a in 1 ..< 3 do if abs(d[a]) * max(box.size[axis], 1e-6) > abs(d[axis]) * max(box.size[a], 1e-6) do axis = a
  if axis == 0 && abs(d.x) < 1e-6 && abs(d.y) < 1e-6 && abs(d.z) < 1e-6 do axis = 1
  normal[axis] = math.sign(d[axis]) if abs(d[axis]) > 1e-6 else fallback
  return
}

@(private = "file")
half_of :: proc(box: Box, fallback: f32) -> Half {
  y, axis := exit(box, fallback)
  x: [3]f32 = {1, 0, 0}
  if axis == 0 do x = {0, 1, 0}
  z := linalg.cross(x, y)
  reach := max(abs(box.centre[axis]) - box.size[axis] / 2, 0)
  at := -y * reach
  frame := Mat{x.x, y.x, z.x, at.x, x.y, y.y, z.y, at.y, x.z, y.z, z.z, at.z, 0, 0, 0, 1}
  plane := [2]int{0 if axis != 0 else 1, 2 if axis != 2 else 1}
  size: [3]f32
  for a, k in ([3]int{plane[0], axis, plane[1]}) do size[k] = box.size[a]
  room: [2]f32
  for a, k in plane do room[k] = box.size[a] / 2 if abs(box.centre[a]) <= box.size[a] else 0
  return {box, frame, reach, room, size, box.centre[plane[0]]}
}

// need is the room a half wants per unit of base: the plate, and what the kind builds up to from it.
@(private = "file")
need :: proc(kind: Kind, parent: bool) -> f32 {
  switch kind {
  case .HINGE:
    return PLATE + 1.0 / 4
  case .BALL:
    return PLATE + (BALL * CUP / 2 if parent else BALL / 2)
  case .TURNTABLE:
    return PLATE
  case .RAIL:
    return 0
  }
  return 0
}

// wanted is the base a size asks for between two halves.
@(private = "file")
wanted :: proc(size: Size, halves: [2]Half) -> f32 {
  side: f32 = max(f32)
  for h in halves do for r in h.room do side = min(side, 2 * max(r, 0))
  return SIZE_BASE[size] * side
}

// joint_room is how much more room than the boxes leave between their faces and the pivot (the least of the two) the hardware
// of `kind` and `size` wants to be built whole, 0 where it fits. Where it does not, the hardware shrinks or is bare: a smaller
// size would fit.
joint_room :: proc(kind: Kind, size: Size, parent, child: Box) -> f32 {
  halves := [2]Half{half_of(parent, 1), half_of(child, -1)}
  base := wanted(size, halves)
  missing: f32
  for h, k in halves do missing = max(missing, need(kind, k == 0) * base - h.reach)
  return max(missing, 0)
}

// joint_make appends to `out` the hardware of a joint of `kind` and `size` between `parent` and `child` (their boxes, each in the
// frame of its half). A joint whose faces leave the pivot outside them has none to stand on and makes none.
joint_make :: proc(kind: Kind, size: Size, parent, child: Box, out: ^[dynamic]Shape) {
  halves := [2]Half{half_of(parent, 1), half_of(child, -1)}
  base := wanted(size, halves)
  if base <= TOUCH do return
  fit := base
  for h, k in halves do if r := need(kind, k == 0); r > 0 do fit = min(fit, h.reach / r)
  bare := fit < PIVOT_ONLY * base
  switch kind {
  case .HINGE:
    hinge(halves, base, fit, bare, out)
  case .BALL:
    ball(halves, base, fit, bare, out)
  case .TURNTABLE:
    turntable(halves, base, fit, bare, out)
  case .RAIL:
    rail(halves, fit, out)
  }
}

// Cut is a shape in a half's frame: a unit mesh sized `size`, centred `at`, `turn`ed about z.
@(private = "file")
Cut :: struct {
  unit: Unit,
  at:   [3]f32,
  size: [3]f32,
  turn: f32,
}

@(private = "file")
put :: proc(out: ^[dynamic]Shape, h: Half, k: int, cut: Cut, pivot := false) {
  if cut.size.x <= TOUCH || cut.size.y <= TOUCH || cut.size.z <= TOUCH do return
  local := h.frame * linalg.matrix4_translate_f32(cut.at) * linalg.matrix4_rotate_f32(cut.turn, {0, 0, 1}) * linalg.matrix4_scale_f32(cut.size)
  append(out, Shape{cut.unit, 0, local, k == 1, pivot})
}

// at_pivot is a shape placed in the joint's own frame, riding the parent.
@(private = "file")
at_pivot :: proc(out: ^[dynamic]Shape, cut: Cut) {
  local := linalg.matrix4_translate_f32(cut.at) * linalg.matrix4_rotate_f32(cut.turn, {0, 0, 1}) * linalg.matrix4_scale_f32(cut.size)
  append(out, Shape{cut.unit, 0, local, false, true})
}

// plate is the plate of a half's hardware, a disc where its box is round.
@(private = "file")
plate :: proc(h: Half, base, depth: f32) -> Cut {
  t := PLATE * base
  if h.box.round do return {.CYLINDER, {0, t / 2, 0}, {base, t, base}, 0}
  return {.BOX, {0, t / 2, 0}, {base, t, depth}, 0}
}

// across is a cylinder lying along x, `length` long and `width` across, `up` from the face and `along` x.
@(private = "file")
across :: proc(length, width, up, along: f32) -> Cut {
  return {.CYLINDER, {along, up, 0}, {width, length, width}, -math.PI / 2}
}

@(private = "file")
shaft :: proc(width, from, to: f32) -> Cut {
  return {.CYLINDER, {0, (from + to) / 2, 0}, {width, to - from, width}, 0}
}

// posts are the thin shafts from each face with room to the pivot a bare joint has, so its pin or orb is held to both.
@(private = "file")
posts :: proc(halves: [2]Half, width: f32, out: ^[dynamic]Shape) {
  for h, k in halves do put(out, h, k, shaft(width, 0, h.reach))
}

// hinge makes a clevis on the parent and a tang on the child, a pin through the pivot across them both; bare, just the pin.
@(private = "file")
hinge :: proc(halves: [2]Half, base, fit: f32, bare: bool, out: ^[dynamic]Shape) {
  along: f32 = max(f32)
  for h in halves do along = min(along, 2 * max(h.room.x, 0))
  if bare {
    at_pivot(out, across(along, base / 4, 0, 0))
    posts(halves, base / 4, out)
    return
  }
  b := fit
  g, d, t := PADDING * b, b / 2, PLATE * b
  at_pivot(out, across(b, b / 4, 0, 0))
  for h, k in halves {
    run := h.reach - t
    put(out, h, k, plate(h, b, d))
    if k == 0 {
      for side in ([2]f32{-1, 1}) {
        at := side * (b - PRONG * b) / 2
        put(out, h, k, {.BOX, {at, t + run / 2, 0}, {PRONG * b, run, d}, 0})
        put(out, h, k, across(PRONG * b, d, h.reach, at))
      }
    } else {
      put(out, h, k, {.BOX, {0, t + run / 2, 0}, {b * (1 - 2 * PRONG) - 2 * g, run, d}, 0})
      put(out, h, k, across(b * (1 - 2 * PRONG) - 2 * g, d, h.reach, 0))
    }
  }
}

// ball makes a cup on the parent and a ball on the child, standing in it; bare, just an orb on the pivot.
@(private = "file")
ball :: proc(halves: [2]Half, base, fit: f32, bare: bool, out: ^[dynamic]Shape) {
  if bare {
    at_pivot(out, {.SPHERE, {}, base * BALL, 0})
    posts(halves, base / 4, out)
    return
  }
  b := fit
  size := b * BALL
  cup := size * CUP
  for h, k in halves {
    put(out, h, k, plate(h, b, b))
    low := h.reach - (cup if k == 0 else size) / 2
    put(out, h, k, shaft(b / 4, PLATE * b, low))
    if k == 0 {
      put(out, h, k, {.BOWL, {0, h.reach, 0}, {cup, cup, cup}, 0})
    } else {
      put(out, h, k, {.SPHERE, {0, h.reach, 0}, {size, size, size}, 0}, true)
    }
  }
}

// turntable makes a plate on each half and a stem from it to the pivot, where the two meet; bare, just the stems.
@(private = "file")
turntable :: proc(halves: [2]Half, base, fit: f32, bare: bool, out: ^[dynamic]Shape) {
  if bare {
    posts(halves, base / 4, out)
    return
  }
  for h, k in halves {
    put(out, h, k, plate(h, fit, fit))
    put(out, h, k, shaft(fit / 2 if h.box.round else fit / 4, PLATE * fit, h.reach))
  }
}

// rail makes a long bar on the parent along x and a carriage on the child, each as tall as the room to the pivot, where they
// slide on each other.
@(private = "file")
rail :: proc(halves: [2]Half, base: f32, out: ^[dynamic]Shape) {
  parent, child := halves[0], halves[1]
  put(out, parent, 0, {.BOX, {parent.centre, parent.reach / 2, 0}, {parent.size.x, parent.reach, base / 3}, 0})
  put(out, child, 1, {.BOX, {0, child.reach / 2, 0}, {base / 2, child.reach, base}, 0})
}
