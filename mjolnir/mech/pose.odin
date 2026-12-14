package mech

import "../animation"
import "core:math/linalg"

// Mat is a placement: a frame's or a piece's, world space unless said otherwise.
Mat :: matrix[4, 4]f32

// joint_value is value k of frame f in pose `values`: held in its stops, taken its turn.
joint_value :: #force_inline proc(f: Frame, values: []f32, k: int) -> f32 {
  v := values[int(f.first) + k]
  return (clamp(v, f.lo[k], f.hi[k]) if f.lo[k] < f.hi[k] else v) * f.turn[k]
}

// joint_local is frame f placed in its parent by pose `values`: its rest, turned or slid by its
// values.
joint_local :: proc(f: Frame, values: []f32) -> Mat {
  angles, slide: [3]f32
  switch f.kind {
  case .FIXED:
  case .PIN:
    angles.x = joint_value(f, values, 0)
  case .SPIN:
    angles.y = joint_value(f, values, 0)
  case .BALL:
    angles = {joint_value(f, values, 0), joint_value(f, values, 1), joint_value(f, values, 2)}
  case .SLIDE:
    slide = {joint_value(f, values, 0), joint_value(f, values, 1), joint_value(f, values, 2)}
  }
  r := f.rest
  return linalg.matrix4_from_trs_f32(r.position + linalg.mul(r.rotation, slide), linalg.normalize(r.rotation * animation.joint_euler(angles)), r.scale)
}

// frames_world places every frame for pose `values` under `root` into `world`. A frame whose `pins`
// placement is set (its [3, 3] not 0) is put there instead, and its children follow it.
frames_world :: proc(rig: Rig, values: []f32, root: Mat, world: []Mat, pins: []Mat = nil) {
  for f, i in rig.frames {
    parent := world[f.parent] if f.parent >= 0 else root
    world[i] = parent * joint_local(f, values)
    if pins != nil && pins[i][3, 3] != 0 do world[i] = pins[i]
  }
}

// pieces_world places every piece on its frame (`world`, frames_world) into `out`.
pieces_world :: proc(rig: Rig, world: []Mat, out: []Mat) {
  for p, i in rig.pieces do out[i] = world[p.frame] * p.local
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
