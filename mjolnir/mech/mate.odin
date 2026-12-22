package mech

import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "../mechjoint"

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

// Mate is the hardware of a joint, on the child: its `size` (mechjoint), or that the joint has no hardware at all.
Mate :: struct {
  size:   mechjoint.Size,
  hidden: bool,
}

// TURNS are the axes a piece turns about, SLIDES those it slides along; those it is free on make its joint.
@(private)
TURNS :: bit_set[Axis;u8]{.ROTATE_X, .ROTATE_Y, .ROTATE_Z}
@(private)
SLIDES :: bit_set[Axis;u8]{.MOVE_X, .MOVE_Y, .MOVE_Z}

// ROUND_UNITS are the units whose joints have discs for plates.
@(private = "file")
ROUND_UNITS :: bit_set[mechjoint.Unit]{.CYLINDER, .HALF_CYLINDER, .CONE, .SPHERE, .PILL_RING}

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
    welded := p.free == {} && p.parent >= 0 && !p.detached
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
  return p.parent >= 0 && !p.detached && p.free & (TURNS | SLIDES) != {}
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

// Joint is the joint of a piece with its parent, the parent's half then the child's, of `kind`. `centred` is whether each half's
// pivot is the middle of the part it hangs from, as at a gimbal's link or a wheel on its axle, before a half looks higher.
@(private)
Joint :: struct {
  half:    [2]Half,
  centred: [2]bool,
  kind:    mechjoint.Kind,
}

// face_toward is the face of a box that direction `v` points out of.
@(private = "file")
face_toward :: proc(v: [3]f32) -> Face {
  far := 0
  for a in 1 ..< 3 do if abs(v[a]) > abs(v[far]) do far = a
  return Face(2 * far + int(v[far] < 0))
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
// a face takes the one its parent's normal points out of. A hinge turns about the axis the child frees in the face's plane,
// a rail slides along the one it frees; the links of a gimbal add their turns to the child's, and a joint of several is a ball.
@(private)
joint_of :: proc(rig: Rig, parts: Parts, c: int) -> (joint: Joint) {
  child := rig.pieces[c]
  hung := stand(parts, parts.head[child.parent], int(child.parent), parts.rest[child.parent] * piece_rest(child))
  joint.half = {hung, stand(parts, c, c, IDENTITY)}
  joint.centred = {hung.bare, joint.half[1].bare}
  turns := child.free & TURNS
  for joint.half[0].bare && rig.pieces[joint.half[0].holder].parent >= 0 {
    above := rig.pieces[joint.half[0].holder]
    joint.half[0] = stand(parts, parts.head[above.parent], int(above.parent), parts.rest[above.parent] * piece_rest(above) * joint.half[0].into)
    joint.half[0].owner, joint.half[0].carry = hung.holder, hung.into * linalg.inverse(joint.half[0].into)
  }
  into := joint.half[0].into
  toward := face_toward(mat_vector(linalg.inverse(into), face_normal(joint.half[0].face)))
  if joint.centred[1] do joint.half[1].face = toward
  normal := face_axis(joint.half[1].face)
  direction := unit_axis(hinge_axis(child.free, normal))
  switch {
  case card(turns) > 1:
    joint.kind = .BALL
  case turns == {}:
    joint.kind = .RAIL
    direction = unit_axis(int(intrinsics.count_trailing_zeros(transmute(u8)(child.free & SLIDES))) - int(Axis.MOVE_X))
  case Axis(normal) in turns:
    joint.kind = .TURNTABLE
  case:
    joint.kind = .HINGE
  }
  joint.half[0].axis = along(mat_vector(into, direction), joint.half[0].face)
  joint.half[1].axis = direction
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

// box_in is the box around `look` placed by `m`, as the hardware sees a part: round where its plates are discs.
@(private = "file")
box_in :: proc(m: Mat, look: Box, round: bool) -> mechjoint.Box {
  low, high := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
  for k in 0 ..< 8 {
    corner := mat_point(m, look.centre + look.size * ([3]f32{f32(k & 1), f32(k >> 1 & 1), f32(k >> 2 & 1)} - 0.5))
    low, high = linalg.min(low, corner), linalg.max(high, corner)
  }
  return {(low + high) / 2, high - low, round}
}

// joint_boxes is what mechjoint is given for child `c`'s joint: each half's frame, on the pivot with x along the axis the
// child turns or slides on (as the parent sees it, and as the child has it) and y out of the face it stands on, and its look
// as a box in that frame.
@(private)
joint_boxes :: proc(rig: Rig, joint: Joint, c: int) -> (held, own: Mat, parent, kid: mechjoint.Box) {
  child := rig.pieces[c]
  half := joint.half
  held = joint_frame(half[0].axis, face_normal(half[0].face), mat_position(half[0].into))
  own = joint_frame(half[1].axis, perpendicular(face_normal(half[1].face), half[1].axis), {})
  round := child.unit in ROUND_UNITS
  return held, own, box_in(linalg.inverse(held), half[0].look, round), box_in(linalg.inverse(own), half[1].look, round)
}

// hub is the disc a joint's child with no look of its own stands on, in the frame of its half: as wide as the part the child
// carries, as far beyond the pivot as the parent's face is before it.
@(private = "file")
hub :: proc(rig: Rig, parts: Parts, c: int, reach: f32) -> mechjoint.Box {
  w := 4 * reach
  for p, i in rig.pieces do if int(p.parent) == c {
    carried := stand_on(parts, parts.head[i], i).size
    w = min(carried.x, carried.z) if min(carried.x, carried.z) > 0 else max(carried.x, carried.z)
    break
  }
  return {{0, reach + w / 16, 0}, {w, w / 8, w}, true}
}

// joint_dress adds the hardware of child `c`'s joint to the pieces its halves ride (mechjoint's, see joint_boxes). A joint
// with a bare parent, or with the child's mate hidden, has none; a child with no look gives only the parent's half.
@(private)
joint_dress :: proc(rig: ^Rig, parts: Parts, joint: Joint, c: int) {
  child := rig.pieces[c]
  parent, kid := joint.half[0], joint.half[1]
  if child.mate.hidden || parent.bare do return
  held, own, parent_box, kid_box := joint_boxes(rig^, joint, c)
  if kid.bare do kid_box = hub(rig^, parts, c, half_reach(parent))
  shapes := make([dynamic]mechjoint.Shape, context.temp_allocator)
  mechjoint.joint_make(joint.kind, child.mate.size, parent_box, kid_box, &shapes)
  for s in shapes {
    if s.child && kid.bare do continue
    local, piece := parent.carry * held * s.local, parent.owner
    if s.child do local, piece = own * s.local, c
    append(&rig.nodes, Node{piece = i32(piece), unit = s.unit, param = s.param, local = local})
  }
}

// perpendicular is `v` made perpendicular to the unit vector `axis`, any perpendicular where it lies along it.
@(private = "file")
perpendicular :: proc(v, axis: [3]f32) -> [3]f32 {
  flat := v - axis * linalg.dot(v, axis)
  if linalg.length2(flat) > 1e-8 do return linalg.normalize(flat)
  return linalg.normalize(linalg.cross(axis, [3]f32{0, 1, 0} if abs(axis.y) < 0.9 else [3]f32{1, 0, 0}))
}
