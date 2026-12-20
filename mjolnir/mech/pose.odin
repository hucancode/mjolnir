package mech

import "core:math/linalg"

// Mat is a placement: a piece's or a node's, world space unless said otherwise.
Mat :: matrix[4, 4]f32

IDENTITY :: Mat(1)

// rig_values is a pose with every piece at its own, the pose nothing has moved yet.
rig_values :: proc(rig: Rig, allocator := context.allocator) -> []f32 {
  out := make([]f32, len(rig.pieces) * AXES, allocator)
  rig_reset(rig, out)
  return out
}

// rig_reset sets every value of `values` to its piece's own.
rig_reset :: proc(rig: Rig, values: []f32) {
  for p, i in rig.pieces {
    pose := p.pose
    copy(values[i * AXES:], pose[:])
  }
}

// rig_override sets slot `slot` of `values` toward `value` by `weight` (0 leaves it, 1 sets it): runtime code
// taking an axis, most often a control's, over from the clips.
rig_override :: proc(values: []f32, slot: int, value, weight: f32) {
  values[slot] += (value - values[slot]) * weight
}

// rig_drive runs every driver of `rig` on `values` at `frame` (the time in frames), each once the values it reads
// are set.
rig_drive :: proc(rig: Rig, values: []f32, frame: f32 = 0) {
  expr_eval(rig.ops[:], values, frame)
}

// pieces_world places every piece for pose `values` under `root` into `world`: a piece sits at its rest in its parent,
// slid then turned in its Euler order, each value held in its stops. A piece whose `pins` placement is set (its [3, 3]
// not 0) is put there instead, and its children follow it: a body riding a path (track_pin). Run rig_drive first.
pieces_world :: proc(rig: Rig, values: []f32, root: Mat, world: []Mat, pins: []Mat = nil) {
  for p, i in rig.pieces {
    parent := world[p.parent] if p.parent >= 0 else root
    world[i] = parent * piece_local(p, values[i * AXES:][:AXES])
    if pins != nil && pins[i][3, 3] != 0 do world[i] = pins[i]
  }
}

// piece_local is where piece `p` sits in its parent for its six pose `values`, held within its stops.
piece_local :: proc(p: Piece, values: []f32) -> Mat {
  v: [AXES]f32
  copy(v[:], values)
  for a in 0 ..< AXES do if p.lo[a] < p.hi[a] do v[a] = clamp(v[a], p.lo[a], p.hi[a])
  return piece_rest(p) * linalg.matrix4_translate_f32({v[3], v[4], v[5]}) * euler_matrix({v[0], v[1], v[2]}, p.order)
}

// nodes_world places every node on its piece (`world`, pieces_world) into `out`.
nodes_world :: proc(rig: Rig, world: []Mat, out: []Mat) {
  for n, i in rig.nodes do out[i] = world[n.piece] * n.local
}

// mat_position is where placement m puts the origin.
mat_position :: #force_inline proc(m: Mat) -> [3]f32 {
  return {m[0, 3], m[1, 3], m[2, 3]}
}

// mat_vector is direction v (no translation) placed by m.
mat_vector :: #force_inline proc(m: Mat, v: [3]f32) -> [3]f32 {
  return (m * [4]f32{v.x, v.y, v.z, 0}).xyz
}

// mat_point is point p placed by m.
mat_point :: #force_inline proc(m: Mat, p: [3]f32) -> [3]f32 {
  return (m * [4]f32{p.x, p.y, p.z, 1}).xyz
}
