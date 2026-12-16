#+build !js
package mech

import "core:math"
import "core:testing"

@(private = "file")
rise :: proc(interpolation: Interpolation, extrapolation := Extrapolation.CONSTANT, before := Cycle.NONE, after := Cycle.NONE) -> (clip: Clip, c: Curve) {
  keys := make([]Key, 2, context.temp_allocator)
  keys[0] = {frame = 0, value = 0, left = {-3, 0}, right = {3, 0}, interpolation = interpolation}
  keys[1] = {frame = 10, value = 10, left = {7, 10}, right = {13, 10}, interpolation = interpolation}
  c = {joint = "j", count = 2, extrapolation = extrapolation, before = before, after = after}
  curves := make([]Curve, 1, context.temp_allocator)
  curves[0] = c
  return {keys = keys, curves = curves}, c
}

@(test)
test_a_curve_passes_through_each_of_its_keys_whatever_the_interpolation :: proc(t: ^testing.T) {
  for ipo in Interpolation {
    for easing in Easing {
      clip, c := rise(ipo)
      clip.keys[0].easing = easing
      clip.keys[0].back, clip.keys[0].amplitude, clip.keys[0].period = 1.70158, 0, 0
      testing.expect(t, abs(curve_eval(clip, c, 0)) < 1e-4, "starts on its first key")
      testing.expect(t, abs(curve_eval(clip, c, 10) - 10) < 1e-4, "ends on its last")
      mid := curve_eval(clip, c, 5)
      testing.expect(t, !math.is_nan(mid) && !math.is_inf(mid), "and stays finite between")
    }
  }
}

@(test)
test_a_constant_key_holds_until_the_next_and_a_linear_one_runs_straight_to_it :: proc(t: ^testing.T) {
  clip, c := rise(.CONSTANT)
  testing.expect_value(t, curve_eval(clip, c, 9.9), 0)
  clip, c = rise(.LINEAR)
  testing.expect(t, abs(curve_eval(clip, c, 2.5) - 2.5) < 1e-5, "a quarter of the way is a quarter of the rise")
}

@(test)
test_a_bezier_key_leaves_its_handle_flat_and_arrives_the_same :: proc(t: ^testing.T) {
  clip, c := rise(.BEZIER)
  testing.expect(t, abs(curve_eval(clip, c, 5) - 5) < 1e-3, "the middle of an S is the middle of the rise")
  testing.expect(t, curve_eval(clip, c, 2) < 2, "it starts slower than a straight line")
  testing.expect(t, curve_eval(clip, c, 8) > 8, "and ends slower too")
}

@(test)
test_handles_reaching_past_the_next_key_never_run_the_curve_back :: proc(t: ^testing.T) {
  clip, c := rise(.BEZIER)
  clip.keys[0].right = {40, 0}
  clip.keys[1].left = {-30, 10}
  last := curve_eval(clip, c, 0)
  for i in 1 ..= 100 {
    v := curve_eval(clip, c, f32(i) / 10)
    testing.expect(t, v >= last - 1e-3, "the rise only goes on")
    last = v
  }
}

@(test)
test_past_its_keys_a_curve_holds_or_goes_on_at_the_slope_it_left_with :: proc(t: ^testing.T) {
  clip, c := rise(.LINEAR, .CONSTANT)
  testing.expect_value(t, curve_eval(clip, c, 25), 10)
  testing.expect_value(t, curve_eval(clip, c, -5), 0)
  clip, c = rise(.LINEAR, .LINEAR)
  testing.expect_value(t, curve_eval(clip, c, 25), 25)
  testing.expect_value(t, curve_eval(clip, c, -5), -5)
}

@(test)
test_a_repeating_curve_starts_over_an_offset_one_climbs_on_and_a_mirrored_one_plays_back :: proc(t: ^testing.T) {
  clip, c := rise(.LINEAR, after = .REPEAT)
  testing.expect(t, abs(curve_eval(clip, c, 25) - 5) < 1e-4, "back at the start of the rise")
  clip, c = rise(.LINEAR, after = .REPEAT_OFFSET)
  testing.expect(t, abs(curve_eval(clip, c, 25) - 25) < 1e-4, "each cycle starts where the last ended")
  clip, c = rise(.LINEAR, after = .MIRROR)
  testing.expect(t, abs(curve_eval(clip, c, 15) - 5) < 1e-4, "the second cycle runs backward")
  testing.expect(t, abs(curve_eval(clip, c, 25) - 5) < 1e-4, "and the third forward again")
}

@(test)
test_a_curve_cycles_before_its_first_key_and_only_for_the_cycles_it_is_given :: proc(t: ^testing.T) {
  clip, c := rise(.LINEAR, before = .REPEAT)
  testing.expect(t, abs(curve_eval(clip, c, -3) - 7) < 1e-4, "before the keys the rise comes round from its end")
  clip, c = rise(.LINEAR, after = .REPEAT)
  clip.curves[0].after_cycles = 1
  c = clip.curves[0]
  testing.expect(t, abs(curve_eval(clip, c, 15) - 5) < 1e-4, "inside its one cycle")
  testing.expect_value(t, curve_eval(clip, c, 35), 10)
}
