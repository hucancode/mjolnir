package mech

import "../animation"
import "core:math/linalg"

// Mat is a placement: a bone's or a node's, world space unless said otherwise.
Mat :: matrix[4, 4]f32

IDENTITY :: Mat(1)

// rig_values is a pose with every channel at its base, the pose nothing has moved yet.
rig_values :: proc(rig: Rig, allocator := context.allocator) -> []f32 {
  out := make([]f32, len(rig.channels), allocator)
  for c, i in rig.channels do out[i] = c.base
  return out
}

// rig_override sets channel `channel` of `values` toward `value` by `weight` (0 leaves it, 1 sets it): runtime code
// taking a channel, most often a control's, over from the clips.
rig_override :: proc(values: []f32, channel: int, value, weight: f32) {
  values[channel] += (value - values[channel]) * weight
}

// rig_drive runs every driver of `rig` on `values` at `frame` (the time in frames), each once the channels it reads
// are set.
rig_drive :: proc(rig: Rig, values: []f32, frame: f32 = 0) {
  for d in rig.drivers do values[d.channel] = expr_eval(rig.ops[d.first:d.first + d.count], values, frame)
}

// bones_world places every bone for pose `values` under `root` into `world`: a bone sits at its rest in its parent,
// slid by its MOVE channels then turned by its ROTATE channels (about x, then y, then z), each value held in its stops.
// A bone whose `pins` placement is set (its [3, 3] not 0) is put there instead, and its children follow it: a body
// riding a path (track_pin). Run rig_drive first.
bones_world :: proc(rig: Rig, values: []f32, root: Mat, world: []Mat, pins: []Mat = nil) {
  turns := make([][3]f32, len(rig.bones), context.temp_allocator)
  slides := make([][3]f32, len(rig.bones), context.temp_allocator)
  for c, i in rig.channels {
    v := values[i]
    if c.lo < c.hi do v = clamp(v, c.lo, c.hi)
    if c.axis <= .ROTATE_Z do turns[c.bone][int(c.axis)] = v
    else do slides[c.bone][int(c.axis) - 3] = v
  }
  for b, i in rig.bones {
    parent := world[b.parent] if b.parent >= 0 else root
    moved := linalg.matrix4_from_trs_f32(slides[i], animation.joint_euler(turns[i]), 1)
    world[i] = parent * transmute(Mat)b.rest * moved
    if pins != nil && pins[i][3, 3] != 0 do world[i] = pins[i]
  }
}

// nodes_world places every node on its bone (`world`, bones_world) into `out`.
nodes_world :: proc(rig: Rig, world: []Mat, out: []Mat) {
  for n, i in rig.nodes do out[i] = world[n.bone] * transmute(Mat)n.local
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
