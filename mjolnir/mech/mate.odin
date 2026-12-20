package mech

import "base:intrinsics"
import "core:math"
import "core:math/linalg"

// Face is a side of a part's look, named by the outward normal.
@(private)
Face :: enum u8 {
  PX,
  NX,
  PY,
  NY,
  PZ,
  NZ,
}

@(private)
Box :: struct {
  centre, size: [3]f32,
}

// Mate is the hardware of a joint, on the child: the `base` of its plates and the `padding` its tang has in the clevis (a zero
// base or padding is derived from the child's joint face and the room the joint has), and whether its plates are discs
// (where the child's look is a round unit they are anyway), or that the joint has no hardware at all.
Mate :: struct {
  base:    f32,
  padding: f32,
  disc:    bool,
  hidden:  bool,
}

// TURNS are the axes a piece turns about; those it is free on make its joint.
@(private)
TURNS :: bit_set[Axis;u8]{.ROTATE_X, .ROTATE_Y, .ROTATE_Z}

@(private)
face_axis :: proc(f: Face) -> int {
  return int(f) / 2
}

@(private)
face_sign :: proc(f: Face) -> f32 {
  return 1 if int(f) % 2 == 0 else -1
}

@(private)
face_normal :: proc(f: Face) -> (n: [3]f32) {
  n[face_axis(f)] = face_sign(f)
  return
}

// Parts are the rigid groups of a rig's pieces: a piece that is free or is a root heads the pieces welded under it, and a
// joint stands on the look of the piece it hangs from if it has one, else of the part it joins.
@(private)
Parts :: struct {
  head: []int, // per piece, the head of its part
  rest: []Mat, // per piece, its placement in its head's frame at its own pose
  look: []Box, // per head, what its part's joints stand on; per welded piece with a look of its own, that look
}

// rig_parts finds the parts of `rig` and their looks. A part's look is its head's own; a head with none has the box around
// the looks welded to it; a part with no look at all is a link, a slab across the middle of its run to the pivot of each
// child, as wide as the part that child carries.
@(private)
rig_parts :: proc(rig: Rig) -> Parts {
  n := len(rig.pieces)
  parts := Parts {
    head = make([]int, n, context.temp_allocator),
    rest = make([]Mat, n, context.temp_allocator),
    look = make([]Box, n, context.temp_allocator),
  }
  low, high := make([][3]f32, n, context.temp_allocator), make([][3]f32, n, context.temp_allocator)
  for i in 0 ..< n do low[i], high[i] = max(f32), -max(f32)
  for p, i in rig.pieces {
    welded := p.free == {} && p.parent >= 0
    pose := p.pose
    parts.head[i] = parts.head[p.parent] if welded else i
    parts.rest[i] = parts.rest[p.parent] * piece_local(p, pose[:]) if welded else IDENTITY
    if p.size != 0 && (parts.head[i] == i || rig.pieces[parts.head[i]].size == 0) do for k in 0 ..< 8 {
      corner := mat_point(parts.rest[i], p.centre + p.size * ([3]f32{f32(k & 1), f32(k >> 1 & 1), f32(k >> 2 & 1)} - 0.5))
      low[parts.head[i]], high[parts.head[i]] = linalg.min(low[parts.head[i]], corner), linalg.max(high[parts.head[i]], corner)
    }
  }
  carry := make([][3]f32, n, context.temp_allocator)
  #reverse for head, h in parts.head do if head == h {
    lookless := low[h].x > high[h].x
    carry[h] = high[h] - low[h]
    run_low, run_high: [3]f32
    for child, c in rig.pieces do if lookless && child.parent >= 0 && parts.head[child.parent] == h {
      pivot := mat_point(parts.rest[child.parent], child.rest_at)
      turn := parts.rest[child.parent] * piece_rest(child)
      along := 0
      for a in 1 ..< 3 do if abs(pivot[a]) > abs(pivot[along]) do along = a
      for a in 0 ..< 3 {
        wide := linalg.dot(linalg.abs([3]f32{turn[a, 0], turn[a, 1], turn[a, 2]}), carry[c]) if parts.head[c] == c && a != along else 0
        middle := pivot[a] / 2 if a == along else pivot[a]
        low[h][a], high[h][a] = min(low[h][a], middle - wide / 2), max(high[h][a], middle + wide / 2)
        run_low[a], run_high[a] = min(run_low[a], min(0, pivot[a]) - wide / 2), max(run_high[a], max(0, pivot[a]) + wide / 2)
      }
    }
    if lookless do carry[h] = run_high - run_low
    if low[h].x > high[h].x do low[h], high[h] = 0, 0
    parts.look[h] = {(low[h] + high[h]) / 2, high[h] - low[h]}
  }
  for p, i in rig.pieces do if p.size != 0 && parts.head[i] != i do parts.look[i] = {p.centre, p.size}
  return parts
}

@(private)
plane_of :: proc(b: Box, f: Face) -> f32 {
  return b.centre[face_axis(f)] + face_sign(f) * b.size[face_axis(f)] / 2
}

// face_exit is the face of `look` that a line from its centre to `at` leaves by.
@(private)
face_exit :: proc(look: Box, at: [3]f32) -> Face {
  d := at - look.centre
  far := 0
  for a in 1 ..< 3 do if abs(d[a]) * max(look.size[far], 1e-6) > abs(d[far]) * max(look.size[a], 1e-6) do far = a
  return Face(2 * far + int(d[far] < 0))
}

// joined is whether piece `p` is a joint rather than a weld.
@(private)
joined :: proc(p: Piece) -> bool {
  return p.parent >= 0 && p.free & TURNS != {}
}

// A joint's plates are sized from the part they stand on: nine tenths of its shorter side, at most twice the room the
// joint has, and a plate's padding is a small share of that.
@(private = "file")
BASE_OF_SIDE :: 0.9
@(private = "file")
BASE_OF_ROOM :: 2
@(private = "file")
PADDING_OF_BASE :: 1.0 / 18

// mate_size is the base and padding of the plates of part `p`'s joint on `face` of its look, with `room` between the
// looks and the pivot (none where it is not above 0): its own, else from the shorter side and the room. A padding
// never leaves the tang less than nothing.
@(private)
mate_size :: proc(p: Piece, look: Box, face: Face, room: f32) -> (base, padding: f32) {
  n := face_axis(face)
  side := min(look.size[(n + 1) % 3], look.size[(n + 2) % 3])
  base = p.mate.base if p.mate.base > 0 else min(BASE_OF_SIDE * side, BASE_OF_ROOM * room if room > 0 else max(f32))
  padding = min(p.mate.padding if p.mate.padding > 0 else PADDING_OF_BASE * base, base / 4)
  return
}

// Fitting is what a half of a joint is made of: plates on the look and what runs from them to the pivot.
@(private)
Fitting :: enum u8 {
  NONE,
  PIN,
  STEM,
  CLEVIS,
  TANG,
  PLATE,
  SOCKET,
  BALL,
  ORB,
}

// Swivel is how a joint turns: about one axis in the plane of its face, about the face's normal, or about several.
@(private = "file")
Swivel :: enum u8 {
  HINGE,
  TURNTABLE,
  SPHERICAL,
}

// FITTINGS is the fittings of a joint's two halves, the parent's then the child's, by its swivel and by whether (the second
// index) both parts leave room between look and pivot for plates and what stands on them. Without room a hinge is one pin
// through both parts and a ball a bare sphere; a turntable is a stem on each part that has any gap, whatever the room.
@(private = "file")
FITTINGS := [Swivel][2][2]Fitting {
  .HINGE     = {{.PIN, .NONE}, {.CLEVIS, .TANG}},
  .TURNTABLE = {{.STEM, .STEM}, {.STEM, .STEM}},
  .SPHERICAL = {{.NONE, .ORB}, {.SOCKET, .BALL}},
}

// Fit is what the shapes of a half are sized by: the `base` of its plates, the `padding` of the tang, the `reach` from
// its look to the pivot, the `width` of the parts across the hinge, and whether its plates are discs.
@(private = "file")
Fit :: struct {
  base, padding, reach, width: f32,
  disc, hinged:                bool,
}

@(private = "file")
ROOM :: 1e-4

// ROUND are the units whose joints have discs for plates.
@(private = "file")
ROUND :: bit_set[Unit]{.CYLINDER, .HALF_CYLINDER, .CONE, .SPHERE, .PILL_RING}

@(private = "file")
plate_thickness :: proc(f: Fit) -> f32 {
  return f.base / 3 if f.disc && !f.hinged else f.base / 8
}

@(private = "file")
span :: proc(look: Box, direction: [3]f32) -> f32 {
  return linalg.dot(linalg.abs(direction), look.size)
}

// joint_frame stands on a face at `at`: x along the hinge, y out of the face.
@(private = "file")
joint_frame :: proc(x, y, at: [3]f32) -> Mat {
  z := linalg.cross(x, y)
  return Mat{
    x.x, y.x, z.x, at.x,
    x.y, y.y, z.y, at.y,
    x.z, y.z, z.z, at.z,
    0, 0, 0, 1,
  }
}

// hinge_axis is the turn a hinge makes, the one a piece frees of the two in the plane of its joint face (the one after the
// normal's, else the next), or that after the normal's where it frees neither.
@(private = "file")
hinge_axis :: proc(free: bit_set[Axis;u8], normal: int) -> int {
  first, second := (normal + 1) % 3, (normal + 2) % 3
  return second if Axis(second) in free && Axis(first) not_in free else first
}

// along is the direction of `v` within `face`'s plane; where `v` is along its normal, the plane's first axis.
@(private = "file")
along :: proc(v: [3]f32, face: Face) -> [3]f32 {
  flat := v - face_normal(face) * linalg.dot(v, face_normal(face))
  return linalg.normalize(flat) if linalg.length2(flat) > 1e-8 else unit_axis((face_axis(face) + 1) % 3)
}

// Seat is the part a half of a joint stands on, and `into` the placement of the joint (the child's frame) in that part.
@(private)
Seat :: struct {
  holder: int,
  into:   Mat,
}

// hang is the seat of the joint of piece `c` on what it hangs from.
@(private = "file")
hang :: proc(rig: Rig, parts: Parts, c: int) -> Seat {
  child := rig.pieces[c]
  if rig.pieces[child.parent].size != 0 do return {int(child.parent), piece_rest(child)}
  return {parts.head[child.parent], parts.rest[child.parent] * piece_rest(child)}
}

@(private = "file")
seat_centred :: proc(parts: Parts, s: Seat) -> bool {
  return linalg.length2(mat_position(s.into) - parts.look[s.holder].centre) < 1e-8
}

// joint_seats are the parts the halves of child `c`'s joint stand on: the part it hangs from and its own. Where the pivot is the
// middle of the part it hangs from, as at the middle of a gimbal, it stands on the nearest part above that it is not the middle of.
@(private)
joint_seats :: proc(rig: Rig, parts: Parts, c: int) -> (seats: [2]Seat) {
  seats = {hang(rig, parts, c), {c, IDENTITY}}
  for seat_centred(parts, seats[0]) && rig.pieces[seats[0].holder].parent >= 0 {
    above := hang(rig, parts, seats[0].holder)
    seats[0] = {above.holder, above.into * seats[0].into}
  }
  return
}

// joint_faces is child `c` with the placement of its joint in the part it hangs from, and the faces its joint stands on: on
// each seat, the one the line from the look's centre to the pivot leaves by.
@(private)
joint_faces :: proc(rig: Rig, parts: Parts, c: int) -> (child: Piece, placed: Mat, faces: [2]Face) {
  seats := joint_seats(rig, parts, c)
  for s, k in seats do faces[k] = face_exit(parts.look[s.holder], mat_position(s.into))
  return rig.pieces[c], seats[0].into, faces
}

// axis_along is the axis of placement `m`'s frame that lies most along `direction`.
@(private = "file")
axis_along :: proc(m: Mat, direction: [3]f32) -> (best: int) {
  for a in 1 ..< 3 do if abs(linalg.dot(mat_vector(m, unit_axis(a)), direction)) > abs(linalg.dot(mat_vector(m, unit_axis(best)), direction)) do best = a
  return
}

// joint_centred is, for each half of child `c`'s joint, whether the pivot is the middle of the look it would stand on, as at a
// gimbal's link or a wheel on its axle: it has no face to stand on, so it has no hardware and no alignment to keep.
@(private)
joint_centred :: proc(rig: Rig, parts: Parts, c: int) -> (centred: [2]bool) {
  own := [2]Seat{hang(rig, parts, c), {c, IDENTITY}}
  for s, k in own do centred[k] = seat_centred(parts, s)
  return
}

// misaligned is whether a hinge's axis does not lie in its parent's joint face, or a turntable's is not along its normal.
@(private)
misaligned :: proc(child: Piece, rest: Mat, faces: [2]Face) -> bool {
  turns := child.free & TURNS
  if card(turns) != 1 do return false
  a := int(intrinsics.count_trailing_zeros(transmute(u8)turns))
  turned := abs(linalg.dot(mat_vector(rest, unit_axis(a)), face_normal(faces[0])))
  return abs(turned - (1 if a == face_axis(faces[1]) else 0)) > 1e-3
}

// Cut is a shape of a half in its frame: a unit mesh sized `size`, centred `at`, turned `turn`.
@(private = "file")
Cut :: struct {
  unit: Unit,
  at:   [3]f32,
  size: [3]f32,
  turn: [3]f32,
}

@(private = "file")
plate :: proc(f: Fit, depth: f32) -> Cut {
  t := plate_thickness(f)
  if f.disc do return {.CYLINDER, {0, t / 2, 0}, {f.base, t, f.base}, {}}
  return {.BOX, {0, t / 2, 0}, {f.base, t, depth}, {}}
}

@(private = "file")
sideways :: proc(length, width, up, across: f32) -> Cut {
  return {.CYLINDER, {across, up, 0}, {width, length, width}, {0, 0, -math.PI / 2}}
}

@(private = "file")
sphere :: proc(f: Fit) -> Cut {
  ball := f.base if f.disc else f.base / 2
  return {.SPHERE, {0, f.reach, 0}, {ball, ball, ball}, {}}
}

// CUP_OF_BALL is how much wider than the ball its cup is.
@(private = "file")
CUP_OF_BALL :: 1.4

// stem_to is a shaft from the plate to height `top`, none where the plate already reaches it.
@(private = "file")
stem_to :: proc(f: Fit, top: f32) -> (out: [dynamic]Cut) {
  out.allocator = context.temp_allocator
  t := plate_thickness(f)
  if top > t do append(&out, Cut{.CYLINDER, {0, t + (top - t) / 2, 0}, {f.base / 4, top - t, f.base / 4}, {}})
  return
}

// cuts are the shapes of a half made of `fitting`.
@(private = "file")
cuts :: proc(fitting: Fitting, f: Fit) -> (out: [dynamic]Cut) {
  out.allocator = context.temp_allocator
  b, g, d := f.base, f.padding, f.base / 2
  t := plate_thickness(f)
  run := f.reach - t
  switch fitting {
  case .NONE:
  case .PIN:
    if f.width > 0 do append(&out, sideways(f.width, b / 4, f.reach, 0))
  case .STEM:
    width := b if f.disc else b / 4
    if f.reach > 0 do append(&out, Cut{.CYLINDER, {0, f.reach / 2, 0}, {width, f.reach, width}, {}})
  case .CLEVIS:
    append(&out, plate(f, d))
    for side in ([2]f32{-1, 1}) {
      append(&out, Cut{.BOX, {side * 3 * b / 8, t + run / 2, 0}, {b / 4, run, d}, {}}, sideways(b / 4, d, f.reach, side * 3 * b / 8))
    }
    append(&out, sideways(b + b / 4, b / 4, f.reach, 0))
  case .TANG:
    append(&out, plate(f, d), Cut{.BOX, {0, t + run / 2, 0}, {b / 2 - 2 * g, run, d}, {}}, sideways(b / 2 - 2 * g, d, f.reach, 0))
  case .PLATE:
    append(&out, plate(f, b))
  case .SOCKET:
    cup := sphere(f).size.x * CUP_OF_BALL
    append(&out, plate(f, b), Cut{.BOWL, {0, f.reach, 0}, {cup, cup, cup}, {}})
    append(&out, ..stem_to(f, f.reach - cup / 2)[:])
  case .BALL:
    append(&out, plate(f, b), sphere(f))
    append(&out, ..stem_to(f, f.reach - sphere(f).size.x / 2)[:])
  case .ORB:
    small := f.base / 2
    append(&out, Cut{.SPHERE, {0, f.reach, 0}, {small, small, small}, {}})
  }
  return
}

// joint_reach is the room each half of child `c`'s joint has between the look of the part it stands on and the pivot, the
// parent's half then the child's.
@(private)
joint_reach :: proc(rig: Rig, parts: Parts, c: int) -> (reach: [2]f32) {
  _, _, faces := joint_faces(rig, parts, c)
  seats := joint_seats(rig, parts, c)
  for s, k in seats do reach[k] = (mat_position(s.into)[face_axis(faces[k])] - plane_of(parts.look[s.holder], faces[k])) * face_sign(faces[k])
  return
}

// joint_dress adds the hardware of child `c`'s joint to it and to the piece it hangs from, so that each half turns with the
// piece it is on (a half standing above the links of a gimbal is carried by the first of them): halves standing on the face of
// each part nearest the pivot, a hinge's pin along the axis the child turns about as the parent sees it.
@(private)
joint_dress :: proc(rig: ^Rig, parts: Parts, c: int) {
  child, _, faces := joint_faces(rig^, parts, c)
  seats := joint_seats(rig^, parts, c)
  centred := joint_centred(rig^, parts, c)
  boxes := [2]Box{parts.look[seats[0].holder], parts.look[seats[1].holder]}
  pivots := [2][3]f32{mat_position(seats[0].into), mat_position(seats[1].into)}
  outward := [2][3]f32{face_normal(faces[0]), face_normal(faces[1])}
  normal := axis_along(seats[0].into, outward[0]) if centred[1] else face_axis(faces[1])
  hinge := unit_axis(hinge_axis(child.free, normal))
  axes := [2][3]f32{along(mat_vector(seats[0].into, hinge), faces[0]), mat_vector(seats[1].into, hinge)}
  across := [2]f32{span(boxes[0], axes[0]), span(boxes[1], axes[1])}
  width := min(across[0] if across[0] > 0 else across[1], across[1] if across[1] > 0 else across[0])
  reach := joint_reach(rig^, parts, c)
  base, padding := mate_size(child, boxes[1], faces[1], min(reach[0], reach[1]))
  turns := child.free & TURNS
  swivel := Swivel.SPHERICAL if card(turns) > 1 else Swivel(int(Axis(normal) in turns))
  half := Fit{base = base, padding = padding, width = width, disc = child.unit in ROUND || child.mate.disc, hinged = swivel == .HINGE}
  hung := hang(rig^, parts, c)
  owners := [2]int{hung.holder, c}
  carried := [2]Mat{linalg.inverse(seats[0].into * linalg.inverse(hung.into)), IDENTITY}
  fits := [2]Fit{half, half}
  roomy := true
  for &fit, k in fits {
    fit.reach = reach[k]
    roomy &&= fit.reach - plate_thickness(fit) > ROOM
  }
  for planned, k in FITTINGS[swivel][int(roomy)] {
    fit := fits[k]
    fitting := Fitting.NONE if child.mate.hidden || seat_centred(parts, seats[k]) else Fitting.PLATE if planned == .STEM && centred[1 - k] else planned
    frame := joint_frame(axes[k], outward[k], pivots[k] - outward[k] * fit.reach)
    for cut in cuts(fitting, fit) {
      local := carried[k] * frame * linalg.matrix4_translate_f32(cut.at) * euler_matrix(cut.turn, .ZYX) * linalg.matrix4_scale_f32(cut.size)
      append(&rig.nodes, Node{piece = i32(owners[k]), unit = cut.unit, local = local})
    }
  }
}
