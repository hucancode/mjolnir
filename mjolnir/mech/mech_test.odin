#+build !js
package mech

import "../geometry"
import "../animation"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"

@(private = "file")
near :: proc(a, b: [3]f32, eps: f32 = 1e-3) -> bool {
  return linalg.length(a - b) <= eps
}

// a straight arm of `links` pins along +y, one unit each, a box piece at each pin's end
@(private = "file")
arm :: proc(links: int) -> (rig: Rig) {
  parent := -1
  for k in 0 ..< links {
    parent = rig_frame(&rig, parent, .PIN, {position = {0, 1 if k > 0 else 0, 0}, rotation = 1, scale = 1})
    g := rig_group(&rig, parent)
    rig_piece(&rig, parent, 0, g, {position = {0, 1, 0}, rotation = 1, scale = 1})
  }
  return
}

@(private = "file")
pose :: proc(rig: Rig, values: []f32, root := Mat(1)) -> (world, pieces: []Mat) {
  world = make([]Mat, len(rig.frames), context.temp_allocator)
  pieces = make([]Mat, len(rig.pieces), context.temp_allocator)
  frames_world(rig, values, root, world)
  pieces_world(rig, world, pieces)
  return
}

@(test)
test_a_pin_turns_its_frame_and_everything_below_it :: proc(t: ^testing.T) {
  rig := arm(3)
  defer rig_destroy(&rig)
  values := make([]f32, rig.values, context.temp_allocator)
  values[1] = math.PI / 2
  world, pieces := pose(rig, values)
  testing.expect(t, near(mat_position(pieces[0]), {0, 1, 0}), "the frame above the pin stays at rest")
  testing.expect(t, near(mat_position(world[1]), {0, 1, 0}), "the pin turns about its own pivot")
  testing.expect(t, near(mat_position(pieces[1]), {0, 1, 1}), "its piece swings a quarter turn about x")
  testing.expect(t, near(mat_position(pieces[2]), {0, 1, 2}), "and the frame below swings with it")
}

@(test)
test_stops_hold_a_value_and_a_mirror_turns_it_back :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  f := rig_frame(&rig, -1, .PIN, turn = {-1, 1, 1}, stops = {{-0.5, 0, 0}, {0.5, 0, 0}})
  values := []f32{2}
  testing.expect_value(t, joint_value(rig.frames[f], values, 0), -0.5)
}

@(test)
test_a_pinned_frame_carries_its_children :: proc(t: ^testing.T) {
  rig := arm(2)
  defer rig_destroy(&rig)
  values := make([]f32, rig.values, context.temp_allocator)
  pins := make([]Mat, len(rig.frames), context.temp_allocator)
  pins[0] = linalg.matrix4_translate_f32({5, 0, 0})
  world := make([]Mat, len(rig.frames), context.temp_allocator)
  frames_world(rig, values, 1, world, pins)
  testing.expect(t, near(mat_position(world[1]), {5, 1, 0}))
}

@(test)
test_a_turning_body_drags_its_tail_behind_then_lets_it_settle :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  base := rig_frame(&rig, -1, .SPIN, {position = {0, 0, -1}, rotation = 1, scale = 1})
  tip := rig_frame(&rig, base, .SPIN, {position = {0, 0, -1}, rotation = 1, scale = 1})
  rest, _ := pose(rig, make([]f32, rig.values, context.temp_allocator))
  drags: [dynamic]Drag
  defer delete(drags)
  drag_chain(&drags, rig, rest, {base, tip}, gain = 0.5, stiffness = 80, damping = 8)
  state := make([]DragState, len(drags), context.temp_allocator)
  values := make([]f32, rig.values, context.temp_allocator)
  first_base, first_tip: f32
  for k in 0 ..< 10 {
    values[0], values[1] = 0, 0
    drag_step(drags[:], state, {0, 1, 0}, {}, 1.0 / 60, values)
    if k == 2 do first_base, first_tip = values[0], values[1]
  }
  testing.expect(t, values[0] < 0 && values[1] < 0, "turning left swings the tail right")
  testing.expect(t, abs(first_base) > abs(first_tip), "the soft tip follows the stiff base")
  for _ in 0 ..< 600 {
    values[0], values[1] = 0, 0
    drag_step(drags[:], state, {}, {}, 1.0 / 60, values)
  }
  testing.expect(t, abs(values[0]) < 1e-3 && abs(values[1]) < 1e-3, "once the turn stops the tail settles straight")
}

@(test)
test_a_swung_arm_recoils_the_spine_then_lets_it_settle :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  spine := rig_frame(&rig, -1, .SPIN, {position = {0, 0, -1}, rotation = 1, scale = 1})
  arm := rig_frame(&rig, -1, .SPIN, {position = {1, 0, 0}, rotation = 1, scale = 1})
  rest, _ := pose(rig, make([]f32, rig.values, context.temp_allocator))
  drags: [dynamic]Drag
  defer delete(drags)
  drag_recoil(&drags, rig, rest, {spine}, arm, gain = 0.5, stiffness = 80, damping = 8)
  state := make([]DragState, len(drags), context.temp_allocator)
  values := make([]f32, rig.values, context.temp_allocator)
  for k in 0 ..< 10 {
    values[0], values[1] = 0, f32(k) * 0.05
    drag_step(drags[:], state, {}, {}, 1.0 / 60, values)
  }
  testing.expect(t, values[0] < 0, "an arm swung forward pushes the spine back")
  for _ in 0 ..< 600 {
    values[0] = 0
    drag_step(drags[:], state, {}, {}, 1.0 / 60, values)
  }
  testing.expect(t, abs(values[0]) < 1e-3, "an arm held still lets the spine settle")
}

@(test)
test_a_chain_rides_its_track_links_kept_and_swayed_by_its_wave :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  chain := make([]int, 4, context.temp_allocator)
  parent := -1
  for k in 0 ..< 4 {
    parent = rig_frame(&rig, parent, .FIXED, {position = {0, 0, -1 if k > 0 else 0}, rotation = 1, scale = 1})
    chain[k] = parent
  }
  rest, _ := pose(rig, make([]f32, rig.values, context.temp_allocator))
  line := geometry.Arc([3]f32){points = {{0, 0, 0}, {20, 0, 0}}}
  geometry.arc_init(&line, line.points)
  defer geometry.arc_destroy(&line)
  pins := make([]Mat, len(rig.frames), context.temp_allocator)
  track_pin(rig, rest, chain, line, 10, 1, {0, 1, 0}, {}, 0, pins)
  for k in 0 ..< 4 do testing.expect(t, near(mat_position(pins[chain[k]]), {10 - f32(k), 0, 0}), "each link one rest length behind the last, on the track")
  testing.expect(t, near(mat_vector(pins[chain[0]], {0, 0, 1}), {1, 0, 0}), "facing along the track")
  track_pin(rig, rest, chain, line, 10, 1, {0, 1, 0}, {amplitude = {0.5, 0}, waves = 0.25, speed = 0}, 0.25, pins)
  testing.expect(t, near(mat_position(pins[chain[0]]), {10, 0, 0}), "the head stays on the track")
  testing.expect(t, abs(mat_position(pins[chain[3]]).z) > 0.1, "the tail sways off it")
}

@(test)
test_gait_patterns_set_when_each_leg_steps :: proc(t: ^testing.T) {
  testing.expect_value(t, pattern_phase(.ALTERNATE, 0, 0, 3), 0)
  testing.expect_value(t, pattern_phase(.ALTERNATE, 0, 1, 3), 0.5)
  testing.expect_value(t, pattern_phase(.ALTERNATE, 1, 0, 3), 0.5)
  testing.expect_value(t, pattern_phase(.WAVE, 0, 1, 4), 0.25)
  testing.expect_value(t, pattern_phase(.WAVE, 1, 1, 4), 0.75)
  testing.expect_value(t, pattern_phase(.WALK, 0, 0, 2), 0.25)
  testing.expect_value(t, pattern_phase(.WALK, 0, 1, 2), 0)
}

// a leg hanging from a body at height 2: hip spin, hip pin, knee pin, two shins of 1.2
@(private = "file")
leg_rig :: proc() -> (rig: Rig, chain: []int) {
  body := rig_frame(&rig, -1, .FIXED, {position = {0, 2, 0}, rotation = 1, scale = 1})
  yaw := rig_frame(&rig, body, .SPIN)
  hip := rig_frame(&rig, yaw, .PIN, {rotation = linalg.quaternion_angle_axis_f32(math.PI, {1, 0, 0}), scale = 1}, stops = {{-2, 0, 0}, {2, 0, 0}})
  knee := rig_frame(&rig, hip, .PIN, {position = {0, 1.2, 0}, rotation = 1, scale = 1}, stops = {{0.05, 0, 0}, {2.8, 0, 0}})
  chain = make([]int, 3, context.temp_allocator)
  chain[0], chain[1], chain[2] = yaw, hip, knee
  return
}

@(test)
test_a_leg_reaches_its_foot_within_its_stops :: proc(t: ^testing.T) {
  rig, chain := leg_rig()
  defer rig_destroy(&rig)
  legs: [dynamic]Leg
  defer delete(legs)
  leg_add(&legs, chain, {0, 1.2, 0}, 0)
  values := make([]f32, rig.values, context.temp_allocator)
  values[2] = 0.3
  world, _ := pose(rig, values)
  target := [3]f32{0.6, 0.2, 0.5}
  leg_reach(rig, legs[0], world, values, target, sweeps = 24)
  world, _ = pose(rig, values)
  foot := mat_point(world[chain[2]], legs[0].sole)
  testing.expect(t, near(foot, target, 0.02), "a reachable foot lands on its target")
  testing.expect(t, values[2] >= 0.05 && values[2] <= 2.8, "the knee bends only within its stops")
}

@(test)
test_a_planted_foot_stays_put_while_the_body_walks_on :: proc(t: ^testing.T) {
  rig, chain := leg_rig()
  defer rig_destroy(&rig)
  legs: [dynamic]Leg
  defer delete(legs)
  leg_add(&legs, chain, {0, 1.2, 0}, 0.5)
  values := make([]f32, rig.values, context.temp_allocator)
  values[2] = 0.3
  rest, _ := pose(rig, values)
  strides := make([]animation.Stride, 1, context.temp_allocator)
  gait := Gait{stride = 1, duty = 0.4, height = 0.3, period = {0.2, 2}}
  feet: [dynamic][3]f32
  defer delete(feet)
  dt :: f32(1.0 / 60)
  for k in 0 ..< 60 {
    root := linalg.matrix4_translate_f32({0, 0, f32(k) * dt})
    world, _ := pose(rig, values, root)
    gait_step(rig, legs[:], strides, gait, rest, world, root, 1, dt, values)
    append(&feet, strides[0].foot)
  }
  testing.expect(t, near(feet[5], feet[20]), "the foot holds still while planted, the first half of its cycle")
  apex: f32
  for f in feet do apex = max(apex, f.y)
  testing.expect(t, abs(apex - gait.height) < 0.05, "a step lifts the foot its height off the ground")
  testing.expect(t, abs(feet[59].y) < 1e-3, "and lands it back on the ground")
}

@(test)
test_assembly_gathers_parts_root_first_and_ends_as_the_body :: proc(t: ^testing.T) {
  rig := arm(3)
  defer rig_destroy(&rig)
  values := make([]f32, rig.values, context.temp_allocator)
  world, live := pose(rig, values)
  out := make([]Mat, len(rig.pieces), context.temp_allocator)
  a := ASSEMBLY
  assemble(rig, world, live, world, 1, a, out)
  for p, i in out do testing.expect(t, p == live[i], "fully assembled is the body itself")
  assemble(rig, world, live, world, 0, a, out)
  for p in out do testing.expect(t, mat_position(p) != {}, "not begun, a piece hangs scattered rather than vanishing")
  scattered := mat_position(out[0])
  span := a.gather + a.stagger + a.jitter + a.fly + a.snap + a.travel
  assemble(rig, world, live, world, (a.gather * 0.4) / span, a, out)
  testing.expect(t, linalg.length(mat_position(out[0]) - scattered) > 1, "the root part is on its way")
  testing.expect(t, mat_position(out[2]) != {}, "while the deepest part has not begun and still hangs scattered")
  gathered := (a.stagger + a.jitter + a.fly + a.snap) / span
  moved, _ := pose(rig, values, linalg.matrix4_translate_f32({50, 0, 0}))
  assemble(rig, moved, live, world, gathered, a, out)
  testing.expect(t, mat_position(out[0]).x < 10, "a gathered part waits limb_axis the body stood when the build began, not riding it")
}

@(test)
test_a_reassembly_is_whole_at_both_ends_and_never_rests_between :: proc(t: ^testing.T) {
  rig := arm(3)
  defer rig_destroy(&rig)
  values := make([]f32, rig.values, context.temp_allocator)
  world, live := pose(rig, values)
  a := ASSEMBLY
  before, now := make([]Mat, len(rig.pieces), context.temp_allocator), make([]Mat, len(rig.pieces), context.temp_allocator)
  reassemble(rig, world, live, world, 0, a, before)
  for p, i in before do testing.expect(t, p == live[i], "whole as the cycle begins")
  reassemble(rig, world, live, world, 1, a, now)
  for p, i in now do testing.expect(t, p == live[i], "and whole as it ends")
  steps := 200
  for k in 1 ..< steps {
    reassemble(rig, world, live, world, f32(k) / f32(steps), a, now)
    travelled: f32
    for p, i in now do travelled += linalg.length(mat_position(p) - mat_position(before[i]))
    if k > steps / 10 && k < steps * 9 / 10 do testing.expect(t, travelled > 0, "some piece is on the move at every step")
    copy(before, now)
  }
}

// a joint of `kind` bolted onto the root, its child's frame a unit below the last bone
@(private = "file")
joined :: proc(kind: JointKind) -> (rig: Rig, mount: Mount) {
  root := rig_frame(&rig, -1, .FIXED)
  g := rig_group(&rig, root)
  size := joint_size(kind, 1)
  mount, _ = joint_add({&rig, g, {box = 0, cylinder = 1, sphere = 2}}, {root, geometry.TRANSFORM_IDENTITY}, {{}, {0, -1, 0}, {1, 0, 0}}, {kind = kind, size = size}, {1, 1, 1})
  return
}

@(test)
test_a_cardan_turns_about_x_then_z_through_one_point :: proc(t: ^testing.T) {
  rig, mount := joined(.CARDAN)
  defer rig_destroy(&rig)
  testing.expect_value(t, rig.values, JOINT_VALUES[.CARDAN])
  at :: proc(rig: Rig, mount: Mount, values: []f32) -> [3]f32 {
    world, _ := pose(rig, values)
    return mat_position(world[mount.bone] * linalg.matrix4_from_trs_f32({0, -1, 0}, 1, 1))
  }
  rest := at(rig, mount, {0, 0})
  bend := at(rig, mount, {math.PI / 2, 0})
  tilt := at(rig, mount, {0, math.PI / 2})
  testing.expect(t, abs(bend.z - rest.z) > 0.1 && abs(bend.x - rest.x) < 1e-3, "the first value swings the child in the yz plane")
  testing.expect(t, abs(tilt.x - rest.x) > 0.1 && abs(tilt.z - rest.z) < 1e-3, "the second swings it in the xy plane")
}

@(test)
test_a_part_stands_as_asked_however_the_joints_under_it_are_turned :: proc(t: ^testing.T) {
  rig, mount := joined(.CARDAN)
  defer rig_destroy(&rig)
  facing := linalg.quaternion_angle_axis_f32(math.PI / 2, {0, 1, 0})
  stood := mount_facing(rig, mount, facing)
  world := make([]Mat, len(rig.frames), context.temp_allocator)
  frames_world(rig, make([]f32, rig.values, context.temp_allocator), 1, world)
  held := linalg.quaternion_from_matrix4_f32(world[stood.bone]) * stood.place.rotation
  testing.expect(t, abs(linalg.quaternion128_dot(held, facing)) > 1 - 1e-4, "at rest the part faces as asked in world axes")
}

@(test)
test_a_part_gathers_in_front_of_its_last_joint_and_seats_by_its_own_face :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  root := rig_frame(&rig, -1, .FIXED)
  face := geometry.Face{{0, 0.3, 0}, {0, 1, 0}, {1, 0, 0}}
  b, m, first := joint_part(&rig, {root, geometry.TRANSFORM_IDENTITY}, {{}, {0, -1, 0}, {1, 0, 0}}, {{kind = .HINGE, size = 1.6}}, face = face)
  _, c := joint_mounts(.HINGE, 1, {}, {})
  testing.expect(t, first == root + 1 && rig.groups[b.group].frame == i32(m.bone), "the group follows the stack's last frame")
  testing.expect(t, near(m.place.position, c.position - linalg.mul(m.place.rotation, face.position)), "the part's face meets the joint's")
}

@(test)
test_a_stack_of_joints_turns_each_on_the_one_before :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  root := rig_frame(&rig, -1, .FIXED)
  g := rig_group(&rig, root)
  joints := []Joint{{kind = .HINGE, size = 1}, {kind = .PIVOT, size = 1}}
  out, first := joint_stack({&rig, g, {box = 0, cylinder = 1, sphere = 2}}, {root, geometry.TRANSFORM_IDENTITY}, {{}, {0, -1, 0}, {1, 0, 0}}, joints, {{1, 1, 1}, {1, 1, 1}})
  testing.expect_value(t, rig.values, 2)
  testing.expect_value(t, out.bone, first + 1)
  testing.expect_value(t, rig.frames[first].kind, Kind.PIN)
  testing.expect_value(t, rig.frames[first + 1].parent, i32(first))
  testing.expect_value(t, rig.frames[first + 1].kind, Kind.SPIN)
}

@(test)
test_a_rig_posed_for_animation_holds_its_frames_stops_and_turns :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  hinge := rig_frame(&rig, -1, .PIN, turn = {-1, 1, 1}, stops = {{-1, 0, 0}, {0.5, 0, 0}})
  pose := rig_pose(rig)
  defer pose_destroy(&pose)
  limit := pose.limits[hinge]
  testing.expect(t, limit.lo.x == -0.5 && limit.hi.x == 1, "its stops are the angles reached after the turn")
  testing.expect(t, limit.lo.y == 0 && limit.hi.y == 0 && limit.lo.z == 0 && limit.hi.z == 0, "it turns about no other axis")
  pose_turn(rig, pose, {2}, root = {0, 3, 0})
  world := make([]Mat, 1, context.temp_allocator)
  frames_world(rig, {2}, 1, world)
  testing.expect(t, abs(linalg.quaternion128_dot(pose.rotations[hinge], linalg.quaternion_from_matrix4_f32(world[0]))) > 1 - 1e-4, "it is posed as the rig is, held in its stops")
  testing.expect_value(t, pose.positions[hinge], [3]f32{0, 3, 0})
}

@(test)
test_a_disc_joint_leaves_its_socket_sideways_and_turns_on_both_discs_and_the_pin :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  root := rig_frame(&rig, -1, .FIXED)
  g := rig_group(&rig, root)
  out, first := joint_add({&rig, g, {box = 0, cylinder = 1, sphere = 2}}, {root, geometry.TRANSFORM_IDENTITY}, {{}, {0, -1, 0}, {1, 0, 0}}, {kind = .DISC, size = 1}, 1)
  testing.expect_value(t, rig.values, 3)
  testing.expect_value(t, out.bone, first + 2)
  limb_axis :: proc(rig: Rig, values: []f32, bone: int) -> [3]f32 {
    world := make([]Mat, len(rig.frames), context.temp_allocator)
    frames_world(rig, values, 1, world)
    return mat_vector(world[bone], {0, -1, 0})
  }
  down := limb_axis(rig, {0, 0, 0}, first + 2)
  testing.expect(t, down.z < -0.99, "at rest the part leaves along the socket's -z")
  spun := limb_axis(rig, {math.PI / 2, 0, 0}, first + 2)
  testing.expect(t, abs(spun.x) > 0.99, "the female disc swings it about the socket's normal")
  swung := limb_axis(rig, {0, math.PI / 2, 0}, first + 2)
  testing.expect(t, abs(swung.y) > 0.99, "the pin raises it about x")
  turned := limb_axis(rig, {0, 0, 1}, first + 2)
  frames: [dynamic]i32
  defer delete(frames)
  for p in rig.pieces do append(&frames, p.frame)
  testing.expect(t, slice.contains(frames[:], i32(first)) && slice.contains(frames[:], i32(first + 1)), "the female fork turns with its disc, the tang with the pin")
  testing.expect(t, linalg.length(turned - down) < 1e-4, "the male disc turns the part about its own axis")
}
