package mech

import "core:math/linalg"
import "../mechjoint"

// Euler is the order a piece's three turns apply in, as Blender names it: the first letter is the turn made first, the
// innermost, so XYZ is Rz * Ry * Rx.
Euler :: enum u8 {
  XYZ,
  XZY,
  YXZ,
  YZX,
  ZXY,
  ZYX,
}

// euler_axes is the axes of each Euler order, the innermost turn first.
euler_axes := [Euler][3]int {
  .XYZ = {0, 1, 2},
  .XZY = {0, 2, 1},
  .YXZ = {1, 0, 2},
  .YZX = {1, 2, 0},
  .ZXY = {2, 0, 1},
  .ZYX = {2, 1, 0},
}

// Piece is a rigid part of a mech as an object tree holds it, placed the way Blender places an object: in its parent by
// `rest_at` and `rest_turn` (XYZ Euler; what Blender calls the parent inverse), then by its own `pose`, its turns about
// x, y, z (in `order`) and slides along them. Its look is unit `unit` of `param` and material `material`, centred
// `centre` from the piece's origin and sized `size`, left out where `size` is zero. A joint's hardware stands on the look
// of the part it joins (rig_parts), with room left between look and pivot where it stands.
// `free` are the axes the piece is posed on; those turns make its joint, dressed with hardware by `mate` (rig_build). A
// pose is held in the stops `lo`..`hi` of each axis (unbounded where lo >= hi).
Piece :: struct {
  name:         string,
  parent:       i32,
  rest_at:      [3]f32,
  rest_turn:    [3]f32,
  order:        Euler,
  pose:         [AXES]f32,
  free:         bit_set[Axis;u8],
  lo, hi:       [AXES]f32,
  stiff:        [3]f32,
  unit:         mechjoint.Unit,
  param:        f32,
  material:     string,
  centre:       [3]f32,
  size:         [3]f32,
  mate:         Mate,
  detached:     bool,
}

// rig_build makes the nodes of `rig` (parents first): the hardware of each joint, then the look of each piece.
rig_build :: proc(rig: ^Rig) {
  clear(&rig.nodes)
  parts := rig_parts(rig^)
  steered := rig_steered(rig^)
  for joint, i in rig_joints(rig^, parts) do if joined(rig.pieces[i]) && !steered[i] do joint_dress(rig, parts, joint, i)
  for p, i in rig.pieces do if p.size != 0 {
    local := linalg.matrix4_translate_f32(p.centre) * linalg.matrix4_scale_f32(p.size)
    append(&rig.nodes, Node{i32(i), p.unit, p.param, p.material, local})
  }
}

// piece_rest is where piece `p` sits in its parent before it is posed.
piece_rest :: proc(p: Piece) -> Mat {
  return linalg.matrix4_translate_f32(p.rest_at) * euler_matrix(p.rest_turn, .XYZ)
}

// euler_matrix is the turn of `angles` (about x, y, z) made in `order`.
euler_matrix :: proc(angles: [3]f32, order: Euler) -> (m: Mat) {
  m = IDENTITY
  for a in euler_axes[order] do m = linalg.matrix4_rotate_f32(angles[a], unit_axis(a)) * m
  return
}

@(private)
unit_axis :: proc(a: int) -> (v: [3]f32) {
  v[a] = 1
  return
}
