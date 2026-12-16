package mech

import "../animation"
import "../geometry"
import "core:math"
import "core:math/linalg"

// Mat is a placement: a frame's or a piece's, world space unless said otherwise.
Mat :: matrix[4, 4]f32

// joint_value is value k of frame f in pose `values`: held in its stops, taken its turn.
joint_value :: #force_inline proc(f: Frame, values: []f32, k: int) -> f32 {
  v := values[int(f.first) + k]
  return (clamp(v, f.lo[k], f.hi[k]) if f.lo[k] < f.hi[k] else v) * f.turn[k]
}

// joint_transform is frame f placed in its parent by pose `values`: its rest, turned or slid by its
// values.
joint_transform :: proc(f: Frame, values: []f32) -> geometry.Transform {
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
  return {r.position + linalg.mul(r.rotation, slide), linalg.normalize(r.rotation * animation.joint_euler(angles)), r.scale}
}

// joint_local is joint_transform as a matrix.
joint_local :: proc(f: Frame, values: []f32) -> Mat {
  t := joint_transform(f, values)
  return linalg.matrix4_from_trs_f32(t.position, t.rotation, t.scale)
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

// frame_limit is the stops of frame f as an animation bone's: the angle (after its turn) each of its values
// may reach about the axis it turns on, free where the frame is, every other axis locked.
@(private)
frame_limit :: proc(f: Frame) -> (limit: animation.JointLimit) {
  axis := [3]int{1 if f.kind == .SPIN else 0, 1, 2}
  count := 0 if f.kind == .SLIDE else KIND_VALUES[f.kind]
  for k in 0 ..< count {
    a, b := f.turn[k] * f.lo[k], f.turn[k] * f.hi[k]
    free := f.lo[k] >= f.hi[k]
    limit.lo[axis[k]] = -math.F32_MAX if free else min(a, b)
    limit.hi[axis[k]] = math.F32_MAX if free else max(a, b)
  }
  return
}

// rig_pose is `rig` as an animation pose to solve IK on: a bone per frame at its rest, holding the stops of the
// frame. pose_turn poses it by values; free it with pose_destroy.
rig_pose :: proc(rig: Rig) -> (pose: animation.Pose) {
  n := len(rig.frames)
  pose = {
    local      = make([]geometry.Transform, n),
    positions  = make([][3]f32, n),
    rotations  = make([]quaternion128, n),
    scales     = make([][3]f32, n),
    parents    = make([]i32, n),
    order      = make([]u32, n),
    lengths    = make([]f32, n),
    rest       = make([]geometry.Transform, n),
    limits     = make([]animation.JointLimit, n),
    root_world = linalg.MATRIX4F32_IDENTITY,
    root_inv   = linalg.MATRIX4F32_IDENTITY,
  }
  for f, i in rig.frames {
    pose.parents[i], pose.order[i], pose.rest[i] = f.parent, u32(i), f.rest
    pose.lengths[i] = linalg.length(f.rest.position)
    pose.limits[i] = frame_limit(f)
  }
  pose_turn(rig, pose, make([]f32, rig.values, context.temp_allocator))
  return
}

// pose_turn poses `pose` (rig_pose) by `values`, the root frames moved by `root`.
pose_turn :: proc(rig: Rig, pose: animation.Pose, values: []f32, root := [3]f32{}) {
  for f, i in rig.frames {
    pose.local[i] = joint_transform(f, values)
    pose.local[i].position += root * f32(int(f.parent < 0))
  }
  animation.pose_compose(pose)
}

// pose_destroy frees a pose rig_pose made.
pose_destroy :: proc(pose: ^animation.Pose) {
  delete(pose.local)
  delete(pose.positions)
  delete(pose.rotations)
  delete(pose.scales)
  delete(pose.parents)
  delete(pose.order)
  delete(pose.lengths)
  delete(pose.rest)
  delete(pose.limits)
  pose^ = {}
}
