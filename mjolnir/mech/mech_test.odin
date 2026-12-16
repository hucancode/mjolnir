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
    drag_seen(drags[:], state, values)
  }
  testing.expect(t, values[0] < 0, "an arm swung forward pushes the spine back")
  for _ in 0 ..< 600 {
    values[0] = 0
    drag_step(drags[:], state, {}, {}, 1.0 / 60, values)
    drag_seen(drags[:], state, values)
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

// a leg hanging from `body` at `at`: a girdle (a slide up, a ball) then the upper and lower leg, a wrist and a paw, all
// hinges about x, standing bent at the lower leg's top and the wrist
@(private = "file")
leg_hung :: proc(rig: ^Rig, body: int, at: [3]f32) -> []int {
  frame :: proc(rig: ^Rig, parent: int, kind: Kind, at: [3]f32, stops: [2][3]f32) -> int {
    return rig_frame(rig, parent, kind, {position = at, rotation = 1, scale = 1}, stops = stops)
  }
  hinge := [2][3]f32{{-2.5, 0, 0}, {2.5, 0, 0}}
  chain := make([]int, 6, context.temp_allocator)
  chain[0] = frame(rig, body, .SLIDE, at, {{0, -0.3, 0}, {0, 0.3, 0}})
  chain[1] = frame(rig, chain[0], .BALL, 0, {{-0.3, -0.3, -0.3}, {0.3, 0.3, 0.3}})
  chain[2] = frame(rig, chain[1], .PIN, {0, -0.2, 0}, hinge)
  chain[3] = frame(rig, chain[2], .PIN, {0, -0.6, -0.3}, hinge)
  chain[4] = frame(rig, chain[3], .PIN, {0, -0.6, 0.3}, hinge)
  chain[5] = frame(rig, chain[4], .PIN, {0, -0.2, 0}, hinge)
  return chain
}

// where the paw's sole is, in the last frame
@(private = "file")
SOLE :: [3]f32{0, -0.1, 0.1}

// four legs under a body, a side's front leg first: left (+x) fore, left hind, right fore, right hind
@(private = "file")
quadruped :: proc(pattern: Pattern) -> (rig: Rig, legs: [dynamic]Leg) {
  body := rig_frame(&rig, -1, .FIXED, {position = {0, 0, 0}, rotation = 1, scale = 1})
  for side in 0 ..< 2 do for place in 0 ..< 2 {
    chain := leg_hung(&rig, body, {0.5 if side == 0 else -0.5, 1.7, 1 if place == 0 else -1})
    leg_add(&legs, chain, 2, SOLE, pattern_phase(pattern, side, place, 2))
  }
  return
}

@(private = "file")
WALK :: Gait{stride = 0.6, swing = 0.25, height = 0.3, shrug = 0.5, foot = 0.5, toe = 0.6, period = {0.6, 0.6}}

// Walker is a body walking a circle of `turn` rad/s at speed 1, its legs posed each tick.
@(private = "file")
Walker :: struct {
  rig:     Rig,
  legs:    [dynamic]Leg,
  strides: []animation.Stride,
  rest:    []Mat,
  values:  []f32,
  world:   []Mat,
  time:    f32,
  turn:    f32,
  root:    Mat,
}

@(private = "file")
walker :: proc(pattern: Pattern, turn: f32 = 0) -> (w: Walker) {
  w.rig, w.legs = quadruped(pattern)
  w.strides = make([]animation.Stride, len(w.legs), context.temp_allocator)
  w.values = make([]f32, w.rig.values, context.temp_allocator)
  w.rest, _ = pose(w.rig, w.values)
  w.turn = turn
  return
}

@(private = "file")
walker_destroy :: proc(w: ^Walker) {
  rig_destroy(&w.rig)
  delete(w.legs)
}

// walker_step walks dt on: along a circle (a straight line for no turn), the legs posed.
@(private = "file")
walker_step :: proc(w: ^Walker, dt: f32, gait := WALK, speed: f32 = 1) {
  w.time += dt
  yaw := w.turn * w.time
  at := [3]f32{speed * w.time, 0, 0}
  if w.turn != 0 {
    r := speed / w.turn
    at = {r * (1 - math.cos(yaw)), 0, r * math.sin(yaw)}
  } else do at = {0, 0, speed * w.time}
  w.root = linalg.matrix4_from_trs_f32(at, linalg.quaternion_angle_axis_f32(yaw, {0, 1, 0}), 1)
  for &v in w.values do v = 0
  w.world = make([]Mat, len(w.rig.frames), context.temp_allocator)
  frames_world(w.rig, w.values, w.root, w.world)
  gait_step(w.rig, w.legs[:], w.strides, gait, w.rest, w.world, w.root, speed, dt, w.values)
  frames_world(w.rig, w.values, w.root, w.world)
}

@(private = "file")
sole_of :: proc(w: Walker, leg: int) -> [3]f32 {
  l := w.legs[leg]
  return mat_point(w.world[l.chain[l.count - 1]], l.sole)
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

// a landed foot has settled flat from this step on (animation.Stride.step)
@(private = "file")
SETTLED :: f32(1.3)

@(test)
test_a_planted_foot_stands_on_its_spot_flat_and_a_stepping_one_reaches_it :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  planted, reached: int
  for _ in 0 ..< 240 {
    walker_step(&w, 1.0 / 60)
    for l, i in w.legs {
      miss := linalg.length(sole_of(w, i) - w.strides[i].foot)
      paw_up := mat_vector(w.world[l.chain[l.count - 1]], {0, 1, 0}).y
      if w.strides[i].foot.y < 1e-3 {
        planted += 1
        testing.expectf(t, miss < 0.02, "leg %d: a planted sole is %.3f off its spot", i, miss)
        if w.strides[i].step > SETTLED do testing.expectf(t, paw_up > 0.98, "leg %d: a planted paw lies flat (up %.3f)", i, paw_up)
      }
      reached += int(miss < 0.02)
    }
  }
  testing.expect(t, planted > 400, "most steps are planted")
  testing.expect(t, reached > 900, "feet in the air are reached too")
}

// A paw that stands tilted at rest still lies flat while planted.
@(test)
test_a_planted_paw_lies_flat_however_it_stands_at_rest :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  for l in w.legs {
    f := &w.rig.frames[l.chain[l.count - 1]]
    f.rest.rotation = linalg.quaternion_angle_axis_f32(0.4, {1, 0, 0}) * f.rest.rotation
  }
  w.rest, _ = pose(w.rig, w.values)
  planted: int
  for _ in 0 ..< 240 {
    walker_step(&w, 1.0 / 60)
    for l, i in w.legs do if w.strides[i].step > SETTLED {
      planted += 1
      paw_up := mat_vector(w.world[l.chain[l.count - 1]], {0, 1, 0}).y
      testing.expectf(t, paw_up > 0.98, "leg %d: a planted paw lies flat (up %.3f)", i, paw_up)
    }
  }
  testing.expect(t, planted > 400, "most steps are planted")
}

// How far the first ball frame of leg 0 turns about x over a few strides.
@(private = "file")
hip_swing_range :: proc(lean: f32) -> f32 {
  w := walker(.WALK)
  defer walker_destroy(&w)
  gait := WALK
  gait.lean = lean
  lo, hi := f32(math.INF_F32), f32(-math.INF_F32)
  for _ in 0 ..< 240 {
    walker_step(&w, 1.0 / 60, gait)
    v := w.values[w.rig.frames[w.legs[0].chain[1]].first]
    lo, hi = min(lo, v), max(hi, v)
  }
  return hi - lo
}

@(test)
test_the_upper_leg_swings_about_the_hip_with_the_foot_by_lean :: proc(t: ^testing.T) {
  testing.expect(t, hip_swing_range(0) < 1e-3, "no lean, no swing")
  testing.expect(t, hip_swing_range(0.6) > 0.1, "the hip swings the upper leg with the foot")
}

@(test)
test_the_girdle_lifts_with_the_foot_and_never_pitches :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  lift, pitch: f32
  for _ in 0 ..< 240 {
    walker_step(&w, 1.0 / 60)
    for l in w.legs {
      lift = max(lift, w.values[int(w.rig.frames[l.chain[0]].first) + 1])
      pitch = max(pitch, abs(w.values[int(w.rig.frames[l.chain[1]].first)]))
    }
  }
  testing.expect(t, abs(lift - WALK.shrug * WALK.height) < 0.05, "the blade rises a share of the way the foot does")
  testing.expect(t, pitch < 0.02, "the girdle turns only to roll and face the leg, it never pitches")
}

@(test)
test_a_foot_arches_up_before_it_goes_ahead :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  rose_first := true
  start: [3]f32
  for _ in 0 ..< 240 {
    walker_step(&w, 1.0 / 60)
    s := w.strides[0]
    if s.foot.y > 0.01 && start == {} do start = s.last_target
    if s.foot.y > 0.01 && s.foot.y < 0.05 && abs(s.foot.z - start.z) > 0.15 do rose_first = false
  }
  testing.expect(t, rose_first, "a foot is well off the ground before it has gone far")
}

@(test)
test_a_paw_points_down_as_it_lifts_off_and_up_as_it_comes_down :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  lifting, landing: int
  for _ in 0 ..< 240 {
    walker_step(&w, 1.0 / 60)
    for l, i in w.legs {
      step := w.strides[i].step
      toes := mat_vector(w.world[l.chain[l.count - 1]], {0, 0, 1}).y
      if step > 0.15 && step < 0.3 {
        lifting += 1
        testing.expectf(t, toes < -0.2, "leg %d: a paw just off the ground points down (%.3f)", i, toes)
      }
      if step > 0.7 && step < 0.85 {
        landing += 1
        testing.expectf(t, toes > 0.2, "leg %d: a paw about to land points up (%.3f)", i, toes)
      }
    }
  }
  testing.expect(t, lifting > 0 && landing > 0, "feet lift off and land")
}

@(test)
test_a_quadruped_walk_lifts_one_foot_at_a_time_hind_before_fore_side_after_side :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  first_lift := [4]int{-1, -1, -1, -1}
  for k in 0 ..< 100 {
    walker_step(&w, 1.0 / 100)
    airborne := 0
    for s, i in w.strides do if s.foot.y > 0.01 {
      airborne += 1
      if first_lift[i] < 0 do first_lift[i] = k
    }
    testing.expectf(t, airborne <= 1, "tick %d: %d feet are in the air", k, airborne)
  }
  fore_left, hind_left, fore_right, hind_right := first_lift[0], first_lift[1], first_lift[2], first_lift[3]
  testing.expect(t, hind_left < fore_left && fore_left < hind_right && hind_right < fore_right, "the feet lift hind left, fore left, hind right, fore right")
}

@(test)
test_walking_a_circle_keeps_each_foot_under_its_hip :: proc(t: ^testing.T) {
  w := walker(.WALK, 0.6)
  defer walker_destroy(&w)
  inv: Mat
  across := [2]f32{1, -1}
  for _ in 0 ..< 600 {
    walker_step(&w, 1.0 / 60)
    if w.time < 2 do continue
    inv = linalg.inverse(w.root)
    for l, i in w.legs {
      in_body := mat_point(inv, w.strides[i].foot)
      hip := mat_point(inv, mat_position(w.world[l.chain[0]]))
      across.x, across.y = min(across.x, abs(in_body.x - hip.x)), max(across.y, abs(in_body.x - hip.x))
    }
  }
  testing.expectf(t, across.y - across.x < 0.25, "(%v) a foot's sideways offset from its hip stays about the same as the body turns", across)
}

@(test)
test_a_planted_foot_keeps_the_way_it_faces_as_the_body_turns :: proc(t: ^testing.T) {
  w := walker(.WALK, 0.6)
  defer walker_destroy(&w)
  for _ in 0 ..< 600 {
    walker_step(&w, 1.0 / 60)
    for l, i in w.legs do if w.strides[i].foot.y < 1e-3 && w.time > 2 {
      toes := mat_vector(w.world[l.chain[l.count - 1]], {0, 0, 1})
      testing.expectf(t, abs(math.remainder(math.atan2(toes.x, toes.z) - w.strides[i].yaw, math.TAU)) < 0.12, "leg %d: a planted paw faces the way it landed", i)
    }
  }
}

@(test)
test_changing_speed_mid_stride_never_lifts_a_planted_foot :: proc(t: ^testing.T) {
  w := walker(.WALK)
  defer walker_destroy(&w)
  for _ in 0 ..< 130 do walker_step(&w, 1.0 / 60, speed = 1)
  planted := [4]bool{}
  for s, i in w.strides do planted[i] = s.foot.y < 1e-3
  walker_step(&w, 1.0 / 60, speed = 3)
  for s, i in w.strides do if planted[i] do testing.expectf(t, s.foot.y < 0.05, "leg %d: a planted foot stays down when the cycle shortens", i)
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
