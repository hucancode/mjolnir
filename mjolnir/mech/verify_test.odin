#+private
package mech

import "core:testing"

// A base, a post standing on it ahead, and a plate sliding on the base along z, its top face on the pivot. Sliding toward
// -z, the plate's face meets the post 0.6 on. It has no hardware, so its looks are all that meet.
slider :: proc(lo, hi: f32, look_y: f32 = -0.1) -> (rig: Rig) {
  rig, _, _ = rig_make(
    {
      {name = "base", parent = -1, unit = .BOX, centre = {0, 0.5, 0}, size = {2, 1, 2}},
      {name = "slide", rest_at = {0, 1.1, 0}, free = {.MOVE_Z}, mate = {hidden = true}, lo = {5 = lo}, hi = {5 = hi}, unit = .BOX, centre = {0, look_y, 0}, size = {0.4, 0.2, 0.4}},
      {name = "post", rest_at = {0, 1.5, -0.9}, unit = .BOX, size = {0.2, 1, 0.2}},
    },
  )
  return
}

@(test)
test_a_slide_clear_over_its_stops_passes :: proc(t: ^testing.T) {
  rig := slider(-0.5, 0.3)
  defer rig_destroy(&rig)
  testing.expect_value(t, len(rig_check(rig, context.temp_allocator)), 0)
}

@(test)
test_a_stop_past_the_clear_range_is_blocked_where_the_nodes_first_meet :: proc(t: ^testing.T) {
  lo :: -1
  rig := slider(lo, 0.3)
  defer rig_destroy(&rig)
  problems := rig_check(rig, context.temp_allocator)
  testing.expect_value(t, len(problems), 1)
  p := problems[0]
  hit :: -0.6
  testing.expect_value(t, p.fault, Fault.BLOCKED)
  testing.expect_value(t, p.piece, "slide")
  testing.expect_value(t, p.axis, Axis.MOVE_Z)
  testing.expectf(t, p.value < hit && p.value >= hit + f32(lo) / SWEEP_STEPS, "the first step past %v, got %v", hit, p.value)
  testing.expect_value(t, p.nodes, [2]i32{1, 2})
  testing.expect(t, abs(p.value - p.clear - f32(lo) / SWEEP_STEPS) < 1e-5 && p.clear > hit, "the clear value is the step before, and it is free")
}

@(test)
test_a_free_piece_with_nothing_on_its_pivot_shows_no_pivot :: proc(t: ^testing.T) {
  rig := slider(-0.5, 0.3, look_y = -0.5)
  defer rig_destroy(&rig)
  problems := rig_check(rig, context.temp_allocator)
  testing.expect_value(t, len(problems), 1)
  testing.expect_value(t, problems[0].fault, Fault.UNSHOWN)
  testing.expect_value(t, problems[0].piece, "slide")
}

@(test)
test_a_detached_piece_has_no_joint_to_show :: proc(t: ^testing.T) {
  rig := slider(-0.5, 0.3, look_y = -0.5)
  defer rig_destroy(&rig)
  rig.pieces[1].detached = true
  testing.expect_value(t, len(rig_check(rig, context.temp_allocator)), 0)
}

@(test)
test_a_node_touching_nothing_floats :: proc(t: ^testing.T) {
  rig, _, _ := rig_make({{name = "base", parent = -1, unit = .BOX, size = {1, 1, 1}}, {name = "stray", rest_at = {0, 2, 0}, unit = .BOX, size = {1, 1, 1}}})
  defer rig_destroy(&rig)
  problems := rig_check(rig, context.temp_allocator)
  testing.expect_value(t, len(problems), 1)
  testing.expect_value(t, problems[0].fault, Fault.FLOATING)
  testing.expect_value(t, problems[0].piece, "stray")
  testing.expect(t, abs(problems[0].value - 1) < 1e-4, "the stray stands 1 off the base")
}

mirrored_legs :: proc(right_stop_lo, right_stop_hi: f32, right_x: f32 = -1) -> (rig: Rig) {
  rig, _, _ = rig_make(
    {
      {name = "root", parent = -1},
      {name = "leg.L", rest_at = {1, 0, 0}, free = {.ROTATE_Z}, lo = {2 = -1}, hi = {2 = 0.5}},
      {name = "leg.R", rest_at = {right_x, 0, 0}, free = {.ROTATE_Z}, lo = {2 = right_stop_lo}, hi = {2 = right_stop_hi}},
    },
  )
  return
}

@(test)
test_sides_swap_by_the_first_side_token_only :: proc(t: ^testing.T) {
  for pair in ([][2]string{{"leg.L", "leg.R"}, {"l_arm", "r_arm"}, {"Left_hand", "Right_hand"}, {"l_toe_l_1", "r_toe_l_1"}}) {
    name, flipped := flip_name(pair[0])
    testing.expect_value(t, name, pair[1])
    testing.expect(t, flipped)
  }
  _, flipped := flip_name("shoulder")
  testing.expect(t, !flipped, "'l' inside a word is not a side")
}

@(test)
test_mirrored_sides_pass_and_a_stop_not_reversed_fails :: proc(t: ^testing.T) {
  good := mirrored_legs(-0.5, 1)
  defer rig_destroy(&good)
  testing.expect_value(t, len(rig_check(good, context.temp_allocator)), 0)
  wrong := mirrored_legs(-1, 0.5)
  defer rig_destroy(&wrong)
  problems := rig_check(wrong, context.temp_allocator)
  testing.expect_value(t, len(problems), 1)
  testing.expect_value(t, problems[0].fault, Fault.MIRROR)
  testing.expect_value(t, problems[0].piece, "leg.L")
}

@(test)
test_a_side_that_stands_on_the_same_side_fails :: proc(t: ^testing.T) {
  rig := mirrored_legs(-0.5, 1, right_x = 1)
  defer rig_destroy(&rig)
  problems := rig_check(rig, context.temp_allocator)
  testing.expect_value(t, len(problems), 1)
  testing.expect_value(t, problems[0].fault, Fault.MIRROR)
  testing.expect_value(t, problems[0].value, 2)
}
