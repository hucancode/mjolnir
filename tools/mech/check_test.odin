#+private
package main

import "core:math"
import "core:math/linalg"
import "core:testing"
import "../../mjolnir/mech"

// arm is a block, a pin lying on it, a post standing on it and a thin arm hinged on the pin, joined to the block
// through the pin. Turning toward -z, the arm's face meets the post's nearest corner, 1.1 up and 0.5 across from the
// pivot.
arm :: proc(lo, hi: f32, pin := true) -> (rig: mech.Rig, post, blade: i32) {
  root := mech.rig_bone(&rig, "root", -1)
  mech.rig_node(&rig, root, .BOX, linalg.matrix4_translate_f32({0, 0.25, 0}))
  elbow := mech.rig_bone(&rig, "elbow", root, linalg.matrix4_translate_f32({0, 1.5, 0}))
  mech.rig_channel(&rig, elbow, .ROTATE_X, lo, hi)
  if pin do mech.rig_node(&rig, root, .CYLINDER, linalg.matrix4_translate_f32({0, 1.5, 0}) * linalg.matrix4_rotate_f32(math.PI / 2, {0, 0, 1}) * linalg.matrix4_scale_f32({0.25, 1.2, 0.25}))
  post = i32(mech.rig_node(&rig, root, .BOX, linalg.matrix4_translate_f32({0, 1.925, -0.6}) * linalg.matrix4_scale_f32({0.2, 0.675, 0.1})))
  blade = i32(mech.rig_node(&rig, elbow, .BOX, linalg.matrix4_translate_f32({0, 1.2, 0}) * linalg.matrix4_scale_f32({0.2, 1, 0.05})))
  return
}

@(test)
test_a_joint_clear_over_its_stops_passes :: proc(t: ^testing.T) {
  rig, _, _ := arm(-0.3, 0.3)
  defer mech.rig_destroy(&rig)
  testing.expect_value(t, len(rig_check(rig, context.temp_allocator)), 0)
}

@(test)
test_a_stop_past_the_clear_range_is_blocked_where_the_nodes_first_meet :: proc(t: ^testing.T) {
  lo :: -1
  rig, post, blade := arm(lo, 0.3)
  defer mech.rig_destroy(&rig)
  problems := rig_check(rig, context.temp_allocator)
  testing.expect_value(t, len(problems), 1)
  p := problems[0]
  // the corner's bearing off the arm, less the angle the arm's half thickness takes at the corner's distance
  hit := -(math.atan2(f32(0.5), 1.1) - math.asin(0.05 / math.hypot(f32(0.5), 1.1)))
  testing.expect_value(t, p.fault, Fault.BLOCKED)
  testing.expect_value(t, p.bone, "elbow")
  testing.expectf(t, p.value < hit && p.value >= hit + f32(lo) / SWEEP_STEPS, "the first step past %v, got %v", hit, p.value)
  testing.expect_value(t, p.nodes, [2]i32{blade, post})
}

@(test)
test_a_hinge_without_its_pin_shows_no_pivot_and_floats :: proc(t: ^testing.T) {
  rig, _, _ := arm(-0.3, 0.3, pin = false)
  defer mech.rig_destroy(&rig)
  problems := rig_check(rig, context.temp_allocator)
  testing.expect_value(t, len(problems), 2)
  testing.expect_value(t, problems[0].fault, Fault.UNSHOWN)
  testing.expect_value(t, problems[1].fault, Fault.FLOATING)
  testing.expect_value(t, problems[1].bone, "elbow")
  testing.expect(t, abs(problems[1].value - 0.45) < 1e-4, "the arm stands 0.45 off the block and the post")
}
