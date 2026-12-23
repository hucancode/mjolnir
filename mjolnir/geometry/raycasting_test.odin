#+build !js
#+private
package geometry

import "core:math"
import "core:math/linalg"
import "core:testing"

@(test)
test_ray_sphere_intersection :: proc(t: ^testing.T) {
  sphere := Sphere {
    center = {0, 0, 0},
    radius = 1,
  }
  // Basic hit
  ray := Ray {
    origin    = {0, 0, 5},
    direction = {0, 0, -1},
  }
  dist, hit := ray_sphere_intersection(ray, sphere)
  testing.expect(t, hit, "Ray should hit sphere")
  testing.expect_value(t, dist, 4.0)
  // Basic miss
  ray2 := Ray {
    origin    = {2, 0, 5},
    direction = {0, 0, -1},
  }
  _, hit2 := ray_sphere_intersection(ray2, sphere)
  testing.expect(t, !hit2, "Ray should miss sphere")
  // Edge cases
  // Tangent ray
  ray_tangent := Ray {
    origin    = {1, 0, 5},
    direction = {0, 0, -1},
  }
  dist3, hit3 := ray_sphere_intersection(ray_tangent, sphere)
  testing.expect(t, hit3, "Tangent ray should hit sphere")
  testing.expect_value(t, dist3, 5.0)
  // Ray starting inside
  ray_inside := Ray {
    origin    = {0, 0, 0},
    direction = {1, 0, 0},
  }
  dist4, hit4 := ray_sphere_intersection(ray_inside, sphere)
  testing.expect(t, hit4, "Ray from inside should hit")
  testing.expect_value(t, dist4, 1.0)
  // Very small sphere
  tiny_sphere := Sphere {
    center = {0, 0, 0},
    radius = 0.001,
  }
  ray_tiny := Ray {
    origin    = {0, 0, 1},
    direction = {0, 0, -1},
  }
  _, hit5 := ray_sphere_intersection(ray_tiny, tiny_sphere)
  testing.expect(t, hit5, "Should hit tiny sphere")
}


@(test)
test_ray_plane_intersection :: proc(t: ^testing.T) {
  down := Ray{origin = {1, 5, 2}, direction = {0, -1, 0}}
  at, hit := ray_plane_intersection(down, {0, 2, 0}, {0, 1, 0})
  dist := linalg.distance(at, down.origin)
  testing.expect(t, hit, "a ray toward the plane hits it")
  testing.expect_value(t, dist, 3.0)
  _, hit = ray_plane_intersection({origin = {0, 5, 0}, direction = {0, 1, 0}}, {0, 2, 0}, {0, 1, 0})
  testing.expect(t, !hit, "a ray away from the plane misses it")
  _, hit = ray_plane_intersection({origin = {0, 5, 0}, direction = {1, 0, 0}}, {0, 2, 0}, {0, 1, 0})
  testing.expect(t, !hit, "a ray parallel to the plane misses it")
  _, hit = ray_plane_intersection(down, {0, 2, 0}, {0, 1, 0}, max_t = 2)
  testing.expect(t, !hit, "a hit beyond max_t is a miss")
}

@(test)
test_ray_aabb_parallel :: proc(t: ^testing.T) {
  // A ray along an edge lies on two slab boundaries, even for negative zero.
  box := Aabb{{0, 0, 0}, {1, 1, 1}}
  for inv in ([]f32{math.INF_F32, -math.INF_F32}) {
    inv_dir := [3]f32{inv, inv, 1}
    near, far := ray_aabb_intersection({0, 1, -1}, inv_dir, box)
    testing.expect_value(t, near, 1)
    testing.expect_value(t, far, 2)
    near, far = ray_aabb_intersection({0, 1.01, -1}, inv_dir, box)
    testing.expect(t, far < near)

    // Triangle bounds can have zero thickness along a parallel axis.
    flat := Aabb{{0, 0, 0}, {0, 1, 1}}
    near, far = ray_aabb_intersection({0, 0.5, -1}, inv_dir, flat)
    testing.expect_value(t, near, 1)
    testing.expect_value(t, far, 2)
  }

  near, far := ray_aabb_intersection({2, 2, 2}, {-1, -1, -1}, box)
  testing.expect_value(t, near, 1)
  testing.expect_value(t, far, 2)
}
