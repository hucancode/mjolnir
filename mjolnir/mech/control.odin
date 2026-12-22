package mech

import "../geometry"
import "../kinematics"
import "core:fmt"
import "core:math"
import "core:math/linalg"

// ControlKind is what a control does to its piece, as Blender's constraint of that name does to a bone:
//
//   IK              turns the `chain` pieces ending at `piece` so that the point `tip` of `piece` reaches `target`, bending toward `pole`.
//   SPLINE_IK       turns the `chain` pieces ending at `piece` to lie along the curve through the `handles`, each as long as at rest.
//   COPY_ROTATION   turns `piece` to face as `target` does.
//   DAMPED_TRACK    turns `piece` so its y axis points at `target`.
//   LIMIT_DISTANCE  pulls `piece` in to within `distance` of `target`.
ControlKind :: enum u8 {
  IK,
  SPLINE_IK,
  COPY_ROTATION,
  DAMPED_TRACK,
  LIMIT_DISTANCE,
}

// Control is a constraint on pieces, solved by rig_solve in the order the rig lists them. It reaches its pieces by turning
// (or, for LIMIT_DISTANCE, sliding) the axes they are posed on, and `weight` of it applies (0 is all of it). A control's
// target, pole and handles are pieces: bones with no look that clips and code pose.
Control :: struct {
  kind:     ControlKind,
  piece:    string,
  target:   string,
  pole:     string,
  handles:  []string,
  chain:    i32,
  tip:      [3]f32,
  distance: f32,
  weight:   f32,
  bound:    Bound `json:"-"`,
}

// Bound is a control's pieces as indices into the rig: `chain` runs from the top of the chain down to `piece`.
Bound :: struct {
  piece, target, pole: int,
  handles, chain:      []int,
}

// rig_steered marks the pieces that are no joint of the mechanism: those a control aims at, curves through, bends toward or
// holds within reach of something, and those with nothing drawn from them. They are what an animator moves, so they get no hardware.
@(private)
rig_steered :: proc(rig: Rig) -> []bool {
  steered := make([]bool, len(rig.pieces), context.temp_allocator)
  mark :: proc(rig: Rig, steered: []bool, name: string) {
    if i, found := piece_find(rig, name); found do steered[i] = true
  }
  for c in rig.controls {
    mark(rig, steered, c.target)
    mark(rig, steered, c.pole)
    for h in c.handles do mark(rig, steered, h)
    if c.kind == .LIMIT_DISTANCE do mark(rig, steered, c.piece)
  }
  drawn := make([]bool, len(rig.pieces), context.temp_allocator)
  #reverse for p, i in rig.pieces {
    drawn[i] ||= p.size != 0
    if p.parent >= 0 do drawn[p.parent] ||= drawn[i]
  }
  for i in 0 ..< len(steered) do steered[i] ||= !drawn[i]
  return steered
}

// controls_bind finds the pieces each control names; it fails on a name that is none, or a chain that leaves the rig.
@(private)
controls_bind :: proc(rig: ^Rig) -> (error: string, ok: bool) {
  find :: proc(rig: Rig, name, what: string) -> (int, string, bool) {
    i, found := piece_find(rig, name)
    return i, "" if found else fmt_error(what, name), found
  }
  for &c in rig.controls {
    delete(c.bound.chain)
    delete(c.bound.handles)
    c.bound = {pole = -1, target = -1}
    c.bound.piece, error, ok = find(rig^, c.piece, "a control constrains")
    if !ok do return
    if c.target != "" {
      c.bound.target, error, ok = find(rig^, c.target, "a control targets")
      if !ok do return
    }
    if c.pole != "" {
      c.bound.pole, error, ok = find(rig^, c.pole, "a control poles")
      if !ok do return
    }
    c.bound.handles = make([]int, len(c.handles))
    for h, k in c.handles {
      c.bound.handles[k], error, ok = find(rig^, h, "a control curves through")
      if !ok do return
    }
    count := max(int(c.chain), 1)
    c.bound.chain = make([]int, count)
    for k, i := count - 1, c.bound.piece; k >= 0; k -= 1 {
      if i < 0 do return "a control's chain runs off the top of the rig", false
      if k > 0 && rig.pieces[i].detached do return "a control's chain has a detached piece below its top", false
      c.bound.chain[k] = i
      i = int(rig.pieces[i].parent)
    }
  }
  return "", true
}

@(private)
fmt_error :: proc(what, name: string) -> string {
  return fmt.tprintf("%s %q, which is no piece", what, name)
}

// rig_solve runs the controls of `rig` on `values` (driven, see rig_drive), each on the pose the ones before left, the rig
// placed under `root`. Run it after rig_drive and before pieces_world.
rig_solve :: proc(rig: Rig, values: []f32, root: Mat) {
  if len(rig.controls) == 0 do return
  world := make([]Mat, len(rig.pieces), context.temp_allocator)
  before := make([]f32, len(values), context.temp_allocator)
  for c in rig.controls {
    pieces_world(rig, values, root, world)
    copy(before, values)
    switch c.kind {
    case .IK:
      solve_ik(rig, c, values, root, world)
    case .SPLINE_IK:
      solve_spline(rig, c, values, root, world)
    case .COPY_ROTATION:
      i := c.bound.piece
      set_turns(rig, values, i, parent_world(rig, world, root, i), rotation_of(world[c.bound.target]))
    case .DAMPED_TRACK:
      i := c.bound.piece
      aim_piece(rig, values, i, parent_world(rig, world, root, i), world[i], mat_position(world[c.bound.target]))
    case .LIMIT_DISTANCE:
      solve_distance(rig, c, values, root, world)
    }
    if c.weight > 0 && c.weight < 1 do for v, k in values do values[k] = math.lerp(before[k], v, c.weight)
  }
}

@(private)
parent_world :: proc(rig: Rig, world: []Mat, root: Mat, i: int) -> Mat {
  parent := rig.pieces[i].parent
  return piece_hold(rig.pieces[i], world[parent] if parent >= 0 else root, root)
}

// rotation_of is the turn of placement `m` alone, whatever its scale.
@(private)
rotation_of :: proc(m: Mat) -> Mat {
  x, y := linalg.normalize(mat_vector(m, {1, 0, 0})), linalg.normalize(mat_vector(m, {0, 1, 0}))
  z := linalg.cross(x, y)
  return Mat{x.x, y.x, z.x, 0, x.y, y.y, z.y, 0, x.z, y.z, z.z, 0, 0, 0, 0, 1}
}

// set_turns turns piece `i`, hung from placement `parent`, to face as `want` does (a rotation in world space): the turns
// its stops allow, the slides as they are.
@(private)
set_turns :: proc(rig: Rig, values: []f32, i: int, parent, want: Mat) {
  p := rig.pieces[i]
  turned := linalg.inverse(rotation_of(piece_rest(p))) * linalg.inverse(rotation_of(parent)) * want
  angles := euler_angles(turned, p.order)
  for a in 0 ..< 3 do values[slot_of(i, Axis(a))] = angles[a]
}

// euler_angles is the turns about x, y, z that make rotation `m` in `order` (euler_matrix's inverse; the middle turn
// within a quarter turn either way).
euler_angles :: proc(m: Mat, order: Euler) -> (angles: [3]f32) {
  a, b, c := euler_axes[order][0], euler_axes[order][1], euler_axes[order][2]
  // an odd order of axes mirrors the frame its last turn is read in
  s: f32 = 1 if (b - a + 3) % 3 == 1 else -1
  p := Mat{}
  p[a, 0], p[b, 1], p[c, 2], p[3, 3] = 1, 1, s, 1
  r := linalg.transpose(p) * m * p
  angles[b] = math.asin(clamp(-r[2, 0], -1, 1))
  angles[a] = math.atan2(r[2, 1], r[2, 2])
  angles[c] = s * math.atan2(r[1, 0], r[0, 0])
  return
}

// aim_piece turns piece `i`, hung from `parent` and now placed `here`, so its y axis points at `at`, as little as it takes.
@(private)
aim_piece :: proc(rig: Rig, values: []f32, i: int, parent, here: Mat, at: [3]f32) {
  want := at - mat_position(here)
  if linalg.length2(want) < 1e-12 do return
  q := linalg.quaternion_between_two_vector3(linalg.normalize(mat_vector(here, {0, 1, 0})), linalg.normalize(want))
  set_turns(rig, values, i, parent, linalg.matrix4_from_quaternion_f32(q) * rotation_of(here))
}

@(private)
solve_distance :: proc(rig: Rig, c: Control, values: []f32, root: Mat, world: []Mat) {
  i := c.bound.piece
  there := mat_position(world[c.bound.target])
  here := mat_position(world[i])
  off := here - there
  if linalg.length(off) <= c.distance do return
  held := there + linalg.normalize(off) * c.distance
  rest := piece_rest(rig.pieces[i])
  slide := mat_point(linalg.inverse(parent_world(rig, world, root, i) * rest), held)
  for a in 0 ..< 3 do values[slot_of(i, Axis(int(Axis.MOVE_X) + a))] = slide[a]
}

// joint_limit_of is the stops of piece `p` as kinematics holds them: its turns within lo..hi where it is posed on them
// and has stops, another held where it is or where a driver sets it.
@(private)
joint_limit_of :: proc(p: Piece, values: []f32, driven: []bool) -> (limit: kinematics.JointLimit) {
  limit = kinematics.JOINT_FREE
  for a in 0 ..< 3 {
    switch {
    case Axis(a) not_in p.free || driven[a]:
      limit.lo[a], limit.hi[a] = values[a], values[a]
    case p.lo[a] < p.hi[a]:
      limit.lo[a], limit.hi[a] = p.lo[a], p.hi[a]
    }
    limit.stiff[a] = p.stiff[a]
  }
  return
}

@(private)
solve_ik :: proc(rig: Rig, c: Control, values: []f32, root: Mat, world: []Mat) {
  pole: Maybe([3]f32)
  if c.bound.pole >= 0 do pole = mat_position(world[c.bound.pole])
  reach_chain(rig, c.bound.chain, c.tip, values, parent_world(rig, world, root, c.bound.chain[0]), mat_position(world[c.bound.target]), pole)
}

// REACH_ITERATIONS bounds an IK solve: a chain at full stretch starting folded needs many steps, and one already reaching stops at the first.
REACH_ITERATIONS :: 100

// joint_frame is the frame in which kinematics sees a piece turn: it turns a joint about x, then y, then z, each about the
// axes already turned, and a piece turns about the axes of its `order` in its parent's. The same turns are those of a frame
// whose x is the axis the piece turns last, y the one between and z the one it turns first, `axis` saying which are which.
// z is negated where that frame would be left-handed, so `sign` turns the other way there.
@(private)
joint_frame :: proc(order: Euler) -> (frame: quaternion128, axis: [3]int, sign: [3]f32) {
  first, middle, last := euler_axes[order][0], euler_axes[order][1], euler_axes[order][2]
  axis = {last, middle, first}
  x, y := unit_axis(last), unit_axis(middle)
  z := linalg.cross(x, y)
  sign = {1, 1, linalg.dot(z, unit_axis(first))}
  frame = linalg.quaternion_from_matrix4_f32(Mat{x.x, y.x, z.x, 0, x.y, y.y, z.y, 0, x.z, y.z, z.z, 0, 0, 0, 0, 1})
  return
}

// reach_chain turns the pieces of `chain` (a piece, then each the child of the one before), hung from placement `above`, so that
// the point `tip` of the last comes to `target` as near as their stops allow, the chain's bend toward `pole`.
reach_chain :: proc(rig: Rig, chain: []int, tip: [3]f32, values: []f32, above: Mat, target: [3]f32, pole: Maybe([3]f32) = nil) {
  n := len(chain)
  pose := kinematics.Pose {
    local      = make([]geometry.Transform, n, context.temp_allocator),
    positions  = make([][3]f32, n, context.temp_allocator),
    rotations  = make([]quaternion128, n, context.temp_allocator),
    scales     = make([][3]f32, n, context.temp_allocator),
    parents    = make([]i32, n, context.temp_allocator),
    order      = make([]u32, n, context.temp_allocator),
    lengths    = make([]f32, n, context.temp_allocator),
    rest       = make([]geometry.Transform, n, context.temp_allocator),
    limits     = make([]kinematics.JointLimit, n, context.temp_allocator),
    root_world = above,
    root_inv   = linalg.inverse(above),
  }
  bones := make([]u32, n, context.temp_allocator)
  frames := make([]quaternion128, n, context.temp_allocator)
  axes := make([][3]int, n, context.temp_allocator)
  signs := make([][3]f32, n, context.temp_allocator)
  driven := make([]bool, len(rig.pieces) * AXES, context.temp_allocator)
  for op in rig.ops do if op.code == .STORE do driven[op.index] = true
  for i, k in chain {
    p := rig.pieces[i]
    frames[k], axes[k], signs[k] = joint_frame(p.order)
    held := linalg.quaternion_inverse(frames[k - 1]) if k > 0 else linalg.QUATERNIONF32_IDENTITY
    at, turn, _ := geometry.decompose_matrix(piece_local(p, values[i * AXES:][:AXES]))
    rest_at, rest_turn, _ := geometry.decompose_matrix(piece_rest(p))
    pose.local[k] = {position = linalg.mul(held, at), rotation = held * turn * frames[k], scale = 1}
    pose.rest[k] = {position = linalg.mul(held, rest_at), rotation = held * rest_turn * frames[k], scale = 1}
    pose.parents[k], pose.order[k], bones[k] = i32(k - 1), u32(k), u32(k)
    pose.lengths[k] = linalg.length(rest_at)
    stops := joint_limit_of(p, values[i * AXES:][:AXES], driven[i * AXES:][:AXES])
    for j in 0 ..< 3 {
      a, b := signs[k][j] * stops.lo[axes[k][j]], signs[k][j] * stops.hi[axes[k][j]]
      pose.limits[k].lo[j], pose.limits[k].hi[j] = min(a, b), max(a, b)
      pose.limits[k].stiff[j] = stops.stiff[axes[k][j]]
    }
  }
  kinematics.pose_compose(pose)
  params := kinematics.IKParams {
    target     = mat_point(pose.root_inv, target),
    end        = linalg.mul(linalg.quaternion_inverse(frames[n - 1]), tip),
    iterations = REACH_ITERATIONS,
  }
  if at, ok := pole.?; ok {
    params.pole, params.pole_weight = mat_point(pose.root_inv, at), 1
    params.middle = kinematics.ik_chain_middle(pose, bones, params.end)
  }
  kinematics.ik_solve(pose, bones, params)
  for i, k in chain {
    held := pose.rotations[k - 1] if k > 0 else linalg.QUATERNIONF32_IDENTITY
    turns := kinematics.joint_angles(pose.rest[k].rotation, linalg.quaternion_inverse(held) * pose.rotations[k], pose.limits[k])
    for j in 0 ..< 3 do values[slot_of(i, Axis(axes[k][j]))] = signs[k][j] * turns[j]
  }
}

// solve_spline lies the chain along the curve through the handles: each piece turns to aim at where its own length from its
// head reaches the curve, past where the piece before reached.
@(private)
solve_spline :: proc(rig: Rig, c: Control, values: []f32, root: Mat, world: []Mat) {
  points := make([][3]f32, len(c.bound.handles), context.temp_allocator)
  for h, k in c.bound.handles do points[k] = mat_position(world[h])
  arc: geometry.Arc([3]f32)
  if !geometry.arc_init(&arc, points) do return
  defer geometry.arc_destroy(&arc)
  chain := c.bound.chain
  held := parent_world(rig, world, root, chain[0])
  reached: f32
  for i, k in chain {
    p := rig.pieces[i]
    here := held * piece_local(p, values[i * AXES:][:AXES])
    length := linalg.length(c.tip)
    if k + 1 < len(chain) do length = linalg.length(mat_position(piece_rest(rig.pieces[chain[k + 1]])))
    reached = curve_reach(arc, mat_position(here), length, reached)
    aim_piece(rig, values, i, held, here, geometry.arc_sample_uniform(arc, reached))
    held = held * piece_local(p, values[i * AXES:][:AXES])
  }
}

// curve_reach is the distance along `arc`, from `from` on, where the curve is `length` from point `head`; the curve's end where it
// never gets so far.
@(private)
curve_reach :: proc(arc: geometry.Arc([3]f32), head: [3]f32, length, from: f32) -> f32 {
  total := geometry.arc_length(arc)
  STEPS :: 16
  step := max(length / STEPS, 1e-4)
  near, far := from, from
  for far < total {
    far = min(far + step, total)
    if linalg.distance(geometry.arc_sample_uniform(arc, far), head) >= length do break
    near = far
  }
  for _ in 0 ..< 20 {
    mid := (near + far) / 2
    if linalg.distance(geometry.arc_sample_uniform(arc, mid), head) < length do near = mid
    else do far = mid
  }
  return far
}
