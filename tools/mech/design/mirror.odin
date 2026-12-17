package design

import "../../../mjolnir/mech"
import "core:math"
import "core:math/linalg"
import "../../../mjolnir/geometry"

@(private = "file")
NEG_Y :: [3]f32{0, -1, 0}

SLOT_FACE :: geometry.Face{{}, NEG_Y, {1, 0, 0}}

Mirror :: struct {
  reflect: matrix[3, 3]f32,
  offset:  [3]f32,
  turn:    [3]bool,
}

MIRROR_NONE :: Mirror{reflect = {1, 0, 0, 0, 1, 0, 0, 0, 1}}

plane_mirror :: proc(p: Symmetry) -> Mirror {
  out := MIRROR_NONE
  if p != .NONE do out.reflect[int(p) - 1, int(p) - 1] = -1
  return out
}

joint_mirror :: proc(j: PartJoint) -> Mirror {
  a, m := joint_mounts(j.kind, j.gap)
  return face_mirror(a.forward, m)
}

face_mirror :: proc(d: [3]f32, m: geometry.Face) -> (out: Mirror) {
  for k in 0 ..< 3 do out.turn[k] = abs(d[k]) < 0.5
  I :: matrix[3, 3]f32{1, 0, 0, 0, 1, 0, 0, 0, 1}
  td := I - 2 * linalg.outer_product(d, d)
  r0 := linalg.matrix3_from_quaternion(geometry.seat(m, PART_FACE).rotation)
  out.reflect = linalg.transpose(r0) * td * r0
  out.offset = linalg.transpose(r0) * (td * m.position - m.position)
  return
}


twist_face :: proc(f: geometry.Face, angle: f32) -> geometry.Face {
  return {f.position, f.normal, linalg.mul(linalg.quaternion_angle_axis(angle, linalg.normalize(f.normal)), f.forward)}
}

mirror_face :: proc(mi: Mirror, f: geometry.Face) -> geometry.Face {
  return {mi.reflect * f.position + mi.offset, mi.reflect * f.normal, -(mi.reflect * f.forward)}
}

mirror_place :: proc(mi: Mirror, place: geometry.Transform, u: mech.Unit) -> geometry.Transform {
  own := matrix[3, 3]f32{0, 0, 1, 0, 1, 0, 1, 0, 0} if u == .QUARTER_CYLINDER else matrix[3, 3]f32{-1, 0, 0, 0, 1, 0, 0, 0, 1}
  q := mi.reflect * linalg.matrix3_from_quaternion(place.rotation) * own
  scale := place.scale.zyx if u == .QUARTER_CYLINDER else place.scale
  return {mi.reflect * place.position + mi.offset, linalg.normalize(linalg.quaternion_from_matrix3(q)), scale}
}
