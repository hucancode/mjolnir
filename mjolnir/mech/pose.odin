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

// pieces_local places every piece in its parent for pose `values` into `local`: at its rest, slid then turned in its Euler
// order, each value held in its stops. Run rig_drive first.
pieces_local :: proc(rig: Rig, values: []f32, local: []Mat) {
  for p, i in rig.pieces do local[i] = piece_local(p, values[i * AXES:][:AXES])
}

// pieces_attach turns the placements of the pieces in their parents (`placed`, pieces_local) into their placements under `root`, in place.
pieces_attach :: proc(rig: Rig, root: Mat, placed: []Mat) {
  for p, i in rig.pieces do placed[i] = piece_hold(p, placed[p.parent] if p.parent >= 0 else root, root) * placed[i]
}

// piece_hold is what piece `p`, hung from placement `parent` in a rig placed under `root`, is placed by: its local placement
// times it gives its placement. It is `parent` itself, but for a detached piece: that goes where its holder takes its rest
// position and turns as the root does, its rest_turn being a turn from the root's axes. A detached piece drops the motion
// of the pieces above it, so a rig keeps for the few that must stay level (a head, a hanging leg).
piece_hold :: proc(p: Piece, parent, root: Mat) -> Mat {
  if !p.detached do return parent
  return linalg.matrix4_translate_f32(mat_point(parent, p.rest_at)) * rotation_of(root) * linalg.matrix4_translate_f32(-p.rest_at)
}

// pieces_world places every piece for pose `values` under `root` into `world`.
pieces_world :: proc(rig: Rig, values: []f32, root: Mat, world: []Mat) {
  pieces_local(rig, values, world)
  pieces_attach(rig, root, world)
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
