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

// Look is a box a part's joints can stand on, in the frame of the part's head: that of piece `piece` of part `part`. A part's
// housing is the look of its head, else the box around the looks welded to it, else its link.
@(private)
Look :: struct {
  part:  int,
  piece: int,
  box:   Box,
}

// Parts are the rigid groups of a rig's pieces: a piece that is free or is a root heads the pieces welded under it.
@(private)
Parts :: struct {
  head:  []int, // per piece, the head of its part
  rest:  []Mat, // per piece, its placement in its head's frame at its own pose
  looks: [dynamic]Look, // every piece's own look, and every part's housing
}

// box_of is the box with corners `low` and `high`.
@(private = "file")
box_of :: proc(low, high: [3]f32) -> Box {
  return {(low + high) / 2, high - low}
}

// rig_parts finds the parts of `rig` and their looks. A part with no look at all is a link: a slab across the middle of its
// run to the pivot of each child, as wide as the part that child carries.
@(private)
rig_parts :: proc(rig: Rig) -> Parts {
  n := len(rig.pieces)
  parts := Parts {
    head  = make([]int, n, context.temp_allocator),
    rest  = make([]Mat, n, context.temp_allocator),
    looks = make([dynamic]Look, context.temp_allocator),
  }
  low, high := make([][3]f32, n, context.temp_allocator), make([][3]f32, n, context.temp_allocator)
  for i in 0 ..< n do low[i], high[i] = max(f32), -max(f32)
  for p, i in rig.pieces {
    welded := p.free == {} && p.parent >= 0
    pose := p.pose
    h := parts.head[p.parent] if welded else i
    parts.head[i] = h
    parts.rest[i] = parts.rest[p.parent] * piece_local(p, pose[:]) if welded else IDENTITY
    if p.size == 0 do continue
    corners_low, corners_high := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
    for k in 0 ..< 8 {
      corner := mat_point(parts.rest[i], p.centre + p.size * ([3]f32{f32(k & 1), f32(k >> 1 & 1), f32(k >> 2 & 1)} - 0.5))
      corners_low, corners_high = linalg.min(corners_low, corner), linalg.max(corners_high, corner)
    }
    append(&parts.looks, Look{h, i, box_of(corners_low, corners_high)})
    if h == i || rig.pieces[h].size == 0 do low[h], high[h] = linalg.min(low[h], corners_low), linalg.max(high[h], corners_high)
  }
  carry := make([][3]f32, n, context.temp_allocator)
  #reverse for head, h in parts.head do if head == h {
    carry[h] = high[h] - low[h]
    if low[h].x > high[h].x {
      link: Box
      link, carry[h] = link_of(rig, parts, h, carry)
      append(&parts.looks, Look{h, h, link})
    } else if rig.pieces[h].size == 0 {
      append(&parts.looks, Look{h, h, box_of(low[h], high[h])})
    }
  }
  return parts
}

// link_of is the slab of part `head`, which has no look, and the size of the run it makes (`carry` the size each part of
// the pieces hung from it has).
@(private = "file")
link_of :: proc(rig: Rig, parts: Parts, head: int, carry: [][3]f32) -> (link: Box, run: [3]f32) {
  low, high := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
  run_low, run_high: [3]f32
  for child, c in rig.pieces do if child.parent >= 0 && parts.head[child.parent] == head {
    pivot := mat_point(parts.rest[child.parent], child.rest_at)
    turn := parts.rest[child.parent] * piece_rest(child)
    along := 0
    for a in 1 ..< 3 do if abs(pivot[a]) > abs(pivot[along]) do along = a
    for a in 0 ..< 3 {
      wide := linalg.dot(linalg.abs([3]f32{turn[a, 0], turn[a, 1], turn[a, 2]}), carry[c]) if parts.head[c] == c && a != along else 0
      middle := pivot[a] / 2 if a == along else pivot[a]
      low[a], high[a] = min(low[a], middle - wide / 2), max(high[a], middle + wide / 2)
      run_low[a], run_high[a] = min(run_low[a], min(0, pivot[a]) - wide / 2), max(run_high[a], max(0, pivot[a]) + wide / 2)
    }
  }
  if low.x > high.x do low, high = 0, 0
  return {(low + high) / 2, high - low}, run_high - run_low
}

// stand_on is the look of part `part` that a joint hanging from piece `from` of it stands on: that of the piece it hangs from
// where that has one, else the part's housing.
@(private)
stand_on :: proc(parts: Parts, part, from: int) -> (chosen: Box) {
  best := 4
  for look in parts.looks do if look.part == part {
    rank := 2 * int(look.piece != from) + int(look.piece != part)
    if rank < best do best, chosen = rank, look.box
  }
  return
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
@(private)
Swivel :: enum u8 {
  HINGE,
  TURNTABLE,
  SPHERICAL,
}

// FITTINGS is the fittings of a joint's two halves, the parent's then the child's, by its swivel, by whether (the second
// index) both parts leave room between look and pivot for plates and what stands on them, and by whether (the last) the
// other half is bare. Without room a hinge is one pin through both parts and a ball a bare sphere; a turntable is a stem on
// each part that has any gap, whatever the room, or just a plate where the other half has nothing to stand on.
@(private = "file")
FITTINGS := [Swivel][2][2][2]Fitting {
  .HINGE     = {{{.PIN, .PIN}, {.NONE, .NONE}}, {{.CLEVIS, .CLEVIS}, {.TANG, .TANG}}},
  .TURNTABLE = {{{.STEM, .PLATE}, {.STEM, .PLATE}}, {{.STEM, .PLATE}, {.STEM, .PLATE}}},
  .SPHERICAL = {{{.NONE, .NONE}, {.ORB, .ORB}}, {{.SOCKET, .SOCKET}, {.BALL, .BALL}}},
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

// DISC_UNITS are the units whose joints have discs for plates.
@(private = "file")
DISC_UNITS :: bit_set[Unit]{.CYLINDER, .HALF_CYLINDER, .CONE, .SPHERE, .PILL_RING}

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

// Half is a half of a joint: the `holder` it stands on (the head of a part), `into` the placement of the child in the holder's
// frame, the `look` it stands on by its `face`, and the `axis` a hinge turns about as
// the holder sees it. Its hardware rides piece `owner` (the holder's, but for a half standing above a gimbal's links: the
// first of them), `carry` the placement of the holder in the owner's frame. It is `bare` where the pivot is the middle of the
// look it ended on, with no face to stand on.
@(private)
Half :: struct {
  holder: int,
  into:   Mat,
  look:   Box,
  face:   Face,
  axis:   [3]f32,
  owner:  int,
  carry:  Mat,
  bare:   bool,
}

// Joint is the joint of a piece with its parent, the parent's half then the child's. `centred` is whether each half's pivot
// is the middle of the part it hangs from, as at a gimbal's link or a wheel on its axle, before a half looks higher.
@(private)
Joint :: struct {
  half:    [2]Half,
  centred: [2]bool,
  swivel:  Swivel,
  width:   f32,
}

// face_toward is the face of a box that direction `v` points out of.
@(private = "file")
face_toward :: proc(v: [3]f32) -> Face {
  far := 0
  for a in 1 ..< 3 do if abs(v[a]) > abs(v[far]) do far = a
  return Face(2 * far + int(v[far] < 0))
}

// narrower is the smaller of two widths, the one that is there where the other is none.
@(private = "file")
narrower :: proc(a, b: f32) -> f32 {
  return min(a, b) if a > 0 && b > 0 else max(a, b)
}

// half_reach is the room between the look a half stands on and the pivot.
@(private)
half_reach :: proc(h: Half) -> f32 {
  return (mat_position(h.into)[face_axis(h.face)] - plane_of(h.look, h.face)) * face_sign(h.face)
}

// stand is the half of a joint hung from piece `from` of part `holder`, with the child placed `into` its frame.
@(private = "file")
stand :: proc(parts: Parts, holder, from: int, into: Mat) -> Half {
  pivot := mat_position(into)
  look := stand_on(parts, holder, from)
  return {holder = holder, into = into, look = look, face = face_exit(look, pivot), owner = holder, carry = IDENTITY, bare = linalg.length2(pivot - look.centre) < 1e-8}
}

// joint_of is the joint of piece `c` with its parent. Each half stands on a look of its part (stand_on), on the face
// the line from the look's middle to the pivot leaves by; where the parent's pivot is the middle of that part, as at a
// gimbal, it stands on the nearest part above that it is not the middle of, riding the piece it hangs from. A child bare of
// a face takes the one its parent's normal points out of. A hinge turns about the axis the child frees in the face's plane.
@(private)
joint_of :: proc(rig: Rig, parts: Parts, c: int) -> (joint: Joint) {
  child := rig.pieces[c]
  hung := stand(parts, parts.head[child.parent], int(child.parent), parts.rest[child.parent] * piece_rest(child))
  joint.half = {hung, stand(parts, c, c, IDENTITY)}
  joint.centred = {hung.bare, joint.half[1].bare}
  for joint.half[0].bare && rig.pieces[joint.half[0].holder].parent >= 0 {
    above := rig.pieces[joint.half[0].holder]
    joint.half[0] = stand(parts, parts.head[above.parent], int(above.parent), parts.rest[above.parent] * piece_rest(above) * joint.half[0].into)
    joint.half[0].owner, joint.half[0].carry = hung.holder, hung.into * linalg.inverse(joint.half[0].into)
  }
  into := joint.half[0].into
  toward := face_toward(mat_vector(linalg.inverse(into), face_normal(joint.half[0].face)))
  if joint.centred[1] do joint.half[1].face = toward
  turns := child.free & TURNS
  normal := face_axis(joint.half[1].face)
  hinge := unit_axis(hinge_axis(child.free, normal))
  joint.swivel = .SPHERICAL if card(turns) > 1 else Swivel(int(Axis(normal) in turns))
  joint.half[0].axis = along(mat_vector(into, hinge), joint.half[0].face)
  joint.half[1].axis = hinge
  joint.width = narrower(span(joint.half[0].look, joint.half[0].axis), span(joint.half[1].look, joint.half[1].axis))
  return
}

// rig_joints is the joint of every piece that makes one (joined).
@(private)
rig_joints :: proc(rig: Rig, parts: Parts) -> []Joint {
  out := make([]Joint, len(rig.pieces), context.temp_allocator)
  for p, i in rig.pieces do if joined(p) do out[i] = joint_of(rig, parts, i)
  return out
}

// misaligned is whether a hinge's axis does not lie in its parent's joint face, or a turntable's is not along its normal.
@(private)
misaligned :: proc(child: Piece, joint: Joint) -> bool {
  turns := child.free & TURNS
  if card(turns) != 1 do return false
  a := int(intrinsics.count_trailing_zeros(transmute(u8)turns))
  turned := abs(linalg.dot(mat_vector(joint.half[0].into, unit_axis(a)), face_normal(joint.half[0].face)))
  return abs(turned - (1 if a == face_axis(joint.half[1].face) else 0)) > 1e-3
}

// joint_dress adds the hardware of child `c`'s joint to the pieces its halves ride: halves standing on the face of the look
// nearest the pivot, a hinge's pin along the axis the child turns about as the parent sees it. A bare half, or any where the
// child's mate is hidden, has none; a turntable half beside a centred one is just a plate.
@(private)
joint_dress :: proc(rig: ^Rig, joint: Joint, c: int) {
  child := rig.pieces[c]
  bare := [2]bool{joint.half[0].bare || child.mate.hidden, joint.half[1].bare || child.mate.hidden}
  centred := [2]bool{joint.centred[0] || child.mate.hidden, joint.centred[1] || child.mate.hidden}
  reach := [2]f32{half_reach(joint.half[0]), half_reach(joint.half[1])}
  base, padding := mate_size(child, joint.half[1].look, joint.half[1].face, min(reach[0], reach[1]))
  fit := Fit{base = base, padding = padding, width = joint.width, disc = child.unit in DISC_UNITS || child.mate.disc, hinged = joint.swivel == .HINGE}
  roomy := reach[0] - plate_thickness(fit) > ROOM && reach[1] - plate_thickness(fit) > ROOM
  for half, k in joint.half do if !bare[k] {
    fit.reach = reach[k]
    outward := face_normal(half.face)
    frame := joint_frame(half.axis, outward, mat_position(half.into) - outward * fit.reach)
    for cut in cuts(FITTINGS[joint.swivel][int(roomy)][k][int(centred[1 - k])], fit) {
      local := half.carry * frame * linalg.matrix4_translate_f32(cut.at) * euler_matrix(cut.turn, .ZYX) * linalg.matrix4_scale_f32(cut.size)
      append(&rig.nodes, Node{piece = i32(half.owner), unit = cut.unit, local = local})
    }
  }
}
