#+build !js
package geometry

import "core:math"
import "core:math/linalg"
import "core:testing"

@(test)
test_obb_overlap_depth_and_gap :: proc(t: ^testing.T) {
  unit := Obb{half_extents = {1, 1, 1}, rotation = linalg.QUATERNIONF32_IDENTITY}
  near, far := unit, unit
  near.center = {1.5, 0, 0}
  far.center = {2.5, 0, 0}
  testing.expect(t, abs(obb_overlap(unit, near) - 0.5) < 1e-5)
  testing.expect(t, abs(obb_overlap(unit, far) + 0.5) < 1e-5)
}

@(test)
test_obb_overlap_sees_a_turned_box_miss_the_corner :: proc(t: ^testing.T) {
  unit := Obb{half_extents = {1, 1, 1}, rotation = linalg.QUATERNIONF32_IDENTITY}
  turned := Obb{{2.3, 2.3, 0}, {1, 1, 1}, linalg.quaternion_angle_axis_f32(math.PI / 4, {0, 0, 1})}
  testing.expect(t, obb_to_aabb(turned).min.x < 1, "their bounds overlap")
  testing.expect(t, obb_overlap(unit, turned) < 0, "the diamond's face clears the square's corner")
}

@(private = "file")
cube_at :: proc(center: [3]f32, turn: quaternion128) -> [8][3]f32 {
  out: [8][3]f32
  for &p, i in out do p = center + linalg.mul(turn, [3]f32{f32(i & 1) * 2 - 1, f32(i >> 1 & 1) * 2 - 1, f32(i >> 2 & 1) * 2 - 1})
  return out
}

@(test)
test_convex_distance_between_hulls :: proc(t: ^testing.T) {
  still := linalg.QUATERNIONF32_IDENTITY
  a := cube_at({}, still)
  apart := cube_at({3, 0.5, 0}, still)
  meeting := cube_at({1.5, 1.5, 1.5}, still)
  corner := cube_at({3, 3, 0}, still)
  diamond := cube_at({2.3, 2.3, 0}, linalg.quaternion_angle_axis_f32(math.PI / 4, {0, 0, 1}))
  testing.expect(t, abs(convex_distance(a[:], apart[:]) - 1) < 1e-4)
  testing.expect_value(t, convex_distance(a[:], meeting[:]), 0)
  testing.expect(t, abs(convex_distance(a[:], corner[:]) - math.SQRT_TWO) < 1e-4, "corner to corner across the diagonal")
  testing.expect(t, abs(convex_distance(a[:], diamond[:]) - (2.3 * math.SQRT_TWO - 1 - math.SQRT_TWO)) < 1e-4, "a turned face to a corner")
}
