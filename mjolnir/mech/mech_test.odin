#+build !js
package mech

import "../geometry"
import "../animation"
import "core:math"
import "core:math/linalg"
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
  testing.expect(t, mat_position(out[0]).x < 10, "a gathered part waits where the body stood when the build began, not riding it")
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
