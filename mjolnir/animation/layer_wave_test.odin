#+build !js
#+private
package animation

import "core:math"
import "core:math/linalg"
import "core:testing"

// A wave of no angle and no twist leaves the chain at rest.
@(test)
test_still_wave_keeps_rest :: proc(t: ^testing.T) {
  rig: Rig
  testing.expect(t, make_test_rig(&rig))
  defer rig_destroy(&rig)
  a: Animator
  animator_init(&a, &rig)
  defer animator_destroy(&a)
  layer_create(&a, &rig, make_wave_layer({waves = 1, speed = 2}), {0, 1, 2, 3})
  for _ in 0 ..< 5 do animator_update(&a, &rig, 0.1)
  testing.expect(t, almost_equal_vec3(model_pos(&a, 3), {0, 3, 0}))
}

// Each link adds its own turn to the turns of the links before it, so the chain curls by their
// sum: with the wave at its crest on every link, the end swings off the straight line.
@(test)
test_wave_turns_add_up_along_the_chain :: proc(t: ^testing.T) {
  rig: Rig
  testing.expect(t, make_test_rig(&rig))
  defer rig_destroy(&rig)
  a: Animator
  animator_init(&a, &rig)
  defer animator_destroy(&a)
  // waves 0: every link in phase; at t = -1/4 wave (speed -1, dt 0.25) sin = 1, each turns `angle`
  angle := f32(math.PI / 8)
  layer_create(&a, &rig, make_wave_layer({angle = angle, speed = -1, axis = {0, 0, 1}}), {0, 1, 2, 3})
  animator_update(&a, &rig, 0.25)
  for k in 1 ..< 4 {
    dir := linalg.normalize(model_pos(&a, k) - model_pos(&a, k - 1))
    want := linalg.mul(linalg.quaternion_angle_axis_f32(angle * f32(k), {0, 0, 1}), [3]f32{0, 1, 0})
    testing.expectf(t, almost_equal_vec3(dir, want), "link %d points %v, the sum of %d turns", k, dir, k)
  }
}

// The wave travels: a link a fraction of the chain further on turns as the one before did that
// fraction of a period earlier.
@(test)
test_wave_travels_along_the_chain :: proc(t: ^testing.T) {
  p := WaveParams{angle = 1, waves = 1, speed = 1}
  for k in 0 ..< 3 {
    later, _ := wave_turn(p, k + 1, 4, 0.25)
    earlier, _ := wave_turn(p, k, 4, 0)
    testing.expect(t, abs(later - earlier) < 1e-5)
  }
}
