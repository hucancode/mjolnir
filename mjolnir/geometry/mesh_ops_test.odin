#+build !js
#+private
package geometry

import "core:math"
import "core:math/linalg"
import "core:testing"

near :: proc(a, b: f32, eps: f32 = 1e-4) -> bool {
  return abs(a - b) < eps
}

// Each ring of a lathed profile lies at its point's radius, and ends off the axis are closed.
@(test)
test_profile_lathe_rings_follow_the_profile :: proc(t: ^testing.T) {
  profile := [][2]f32{{0, 0.2}, {0.5, 0.5}, {1, 0.1}}
  mesh := make_profile_lathe(profile, 6)
  defer mesh_destroy(mesh)
  for v in mesh.vertices {
    r := linalg.length(v.position.xz)
    for p in profile do if near(v.position.y, p.x) && r > 1e-4 do testing.expectf(t, near(r, p.y), "ring at %v has radius %v", p.x, r)
  }
  top, bottom := false, false
  for v in mesh.vertices {
    top ||= near(v.position.y, 1) && v.normal.y > 0.99
    bottom ||= near(v.position.y, 0) && v.normal.y < -0.99
  }
  testing.expect(t, top && bottom, "both open ends are capped")
}

// A flat lathe is squashed along Z: a spindle becomes a blade.
@(test)
test_flat_lathe_is_squashed_along_z :: proc(t: ^testing.T) {
  mesh := make_profile_lathe({{0, 0.5}, {1, 0.5}}, 8, flat = 0.9)
  defer mesh_destroy(mesh)
  box := aabb_from_vertices(mesh.vertices)
  testing.expect(t, near(box.max.x, 0.5))
  testing.expect(t, box.max.z < 0.06)
}

// An extruded concave outline keeps every outline point on both faces, and its caps cover the
// outline's area exactly (no triangle spills over the notch).
@(test)
test_concave_extrusion_caps_cover_the_outline :: proc(t: ^testing.T) {
  // an L, clockwise
  outline := [][2]f32{{0, 0}, {0, 2}, {1, 2}, {1, 1}, {2, 1}, {2, 0}}
  mesh := make_extrusion(outline, 1)
  defer mesh_destroy(mesh)
  area: f32
  for k := 0; k + 2 < len(mesh.indices); k += 3 {
    a, b, c := mesh.vertices[mesh.indices[k]], mesh.vertices[mesh.indices[k + 1]], mesh.vertices[mesh.indices[k + 2]]
    if a.normal.z > 0.99 do area += linalg.cross(b.position.xy - a.position.xy, c.position.xy - a.position.xy) / 2
  }
  testing.expect(t, near(area, 3), "the front cap is the L's area, wound to face +Z")
}

// A sweep's rings are centred on its path and as wide as the radius eased along it.
@(test)
test_sweep_follows_its_path :: proc(t: ^testing.T) {
  square := [][2]f32{{1, 0}, {0, 1}, {-1, 0}, {0, -1}}
  path := [][3]f32{{0, 0, 0}, {0, 1, 0}, {1, 2, 0}}
  mesh := make_sweep(square, path, {0.5, 0.1})
  defer mesh_destroy(mesh)
  for k in 0 ..< 3 {
    centre: [3]f32
    for j in 0 ..< 4 do centre += mesh.vertices[k * 5 + j].position
    centre /= 4
    testing.expectf(t, linalg.length(centre - path[k]) < 1e-4, "ring %d sits on the path", k)
    r := linalg.length(mesh.vertices[k * 5].position - path[k])
    testing.expectf(t, near(r, math.lerp(f32(0.5), 0.1, f32(k) / 2)), "ring %d radius %v", k, r)
  }
}

// An array lays out copies each one step further; rigged, copy k rides joint k, and the chain's
// pivots fall between its links.
@(test)
test_rigged_array_is_a_chain_of_links :: proc(t: ^testing.T) {
  link := make_cube()
  defer mesh_destroy(link)
  chain := mesh_array(link, 4, {position = {0, 3, 0}, rotation = linalg.QUATERNIONF32_IDENTITY, scale = {1, 1, 1}}, rig = true)
  defer mesh_destroy(chain)
  testing.expect_value(t, len(chain.vertices), 4 * len(link.vertices))
  testing.expect_value(t, mesh_joint_count(chain), 4)
  for s, i in chain.skinnings do testing.expect_value(t, int(s.joints[0]), i / len(link.vertices))
  pivots := mesh_joint_pivots(chain, context.temp_allocator)
  testing.expect(t, near(pivots[0].y, -1.5) && near(pivots[1].y, 1.5) && near(pivots[3].y, 7.5), "joints turn between links")
}

// Merging a rigged part with a plain one keeps the rig, the plain part riding joint 0.
@(test)
test_merge_keeps_skinning :: proc(t: ^testing.T) {
  cube := make_cube()
  defer mesh_destroy(cube)
  head := mesh_bind(cube, 3)
  defer mesh_destroy(head)
  parts := []Mesh{cube, head}
  places := []Transform{TRANSFORM_IDENTITY, TRANSFORM_IDENTITY}
  both := mesh_merge(parts, places)
  defer mesh_destroy(both)
  testing.expect_value(t, len(both.skinnings), len(both.vertices))
  testing.expect_value(t, both.skinnings[0].joints[0], 0)
  testing.expect_value(t, both.skinnings[len(cube.vertices)].joints[0], 3)
}

// A mirror doubles a mesh into a symmetric one whose mirrored half still faces outward.
@(test)
test_mirror_is_symmetric_and_faces_out :: proc(t: ^testing.T) {
  half := make_profile_lathe({{0, 0.3}, {1, 0.3}}, 6)
  defer mesh_destroy(half)
  mesh_transform(half, {position = {1, 0, 0}, rotation = linalg.QUATERNIONF32_IDENTITY, scale = {1, 1, 1}})
  both := mesh_mirror(half, .X)
  defer mesh_destroy(both)
  box := aabb_from_vertices(both.vertices)
  testing.expect(t, near(box.min.x, -box.max.x))
  n := len(half.indices)
  for k := n; k + 2 < len(both.indices); k += 3 {
    a, b, c := both.vertices[both.indices[k]].position, both.vertices[both.indices[k + 1]].position, both.vertices[both.indices[k + 2]].position
    face := linalg.cross(b - a, c - a)
    centre := (a + b + c) / 3
    if linalg.length(face) > 1e-6 && abs(centre.y - 0.5) < 0.4 do testing.expect(t, linalg.dot(face, centre - {-1, centre.y, 0}) > 0, "a mirrored side faces away from its axis")
  }
}

// A taper scales cross-sections by its curve along the axis.
@(test)
test_taper_scales_along_the_axis :: proc(t: ^testing.T) {
  rod := make_profile_lathe({{0, 1}, {1, 1}}, 8)
  defer mesh_destroy(rod)
  spear := mesh_taper(rod, .Y, {{0, 1}, {1, 0}})
  defer mesh_destroy(spear)
  for v in spear.vertices do testing.expect(t, linalg.length(v.position.xz) <= 1 - v.position.y + 1e-4)
}

// A twist turns the far end by its angle and leaves the near end; a bend curls an axis into an
// arc that keeps its length.
@(test)
test_twist_and_bend :: proc(t: ^testing.T) {
  bar := make_extrusion({{-0.1, 0}, {0.1, 0}, {0.1, 2}, {-0.1, 2}}, 0.5)
  defer mesh_destroy(bar)
  twisted := mesh_twist(bar, .Y, 90)
  defer mesh_destroy(twisted)
  for v, i in twisted.vertices do if near(bar.vertices[i].position.y, 2) {
    testing.expect(t, near(v.position.x, bar.vertices[i].position.z) && near(v.position.z, -bar.vertices[i].position.x), "the top turned a quarter about +Y")
  }
  spine := make_sweep({{0.01, 0}, {0, 0.01}, {-0.01, 0}}, {{0, 0, 0}, {0, 1, 0}, {0, 2, 0}})
  defer mesh_destroy(spine)
  bent := mesh_bend(spine, .Y, 180)
  defer mesh_destroy(bent)
  lo, hi := mesh_extent(bent, .Z)
  testing.expect(t, near(hi - lo, 4 / math.PI, 0.05), "half a turn of length 2 spans its diameter")
}

// Jitter and displacement are the same for a seed and differ between seeds.
@(test)
test_random_ops_follow_their_seed :: proc(t: ^testing.T) {
  rod := make_profile_lathe({{0, 0.5}, {0.25, 0.5}, {0.5, 0.5}, {0.75, 0.5}, {1, 0.5}}, 6)
  defer mesh_destroy(rod)
  a, b, c := mesh_jitter(rod, .Y, 0.3, 1), mesh_jitter(rod, .Y, 0.3, 1), mesh_jitter(rod, .Y, 0.3, 2)
  defer {mesh_destroy(a); mesh_destroy(b); mesh_destroy(c)}
  same, differ := true, false
  for v, i in a.vertices {
    same &&= v.position == b.vertices[i].position
    differ ||= v.position != c.vertices[i].position
  }
  testing.expect(t, same && differ)
  d, e := mesh_displace(rod, 0.1, 3, 7), mesh_displace(rod, 0.1, 3, 7)
  defer {mesh_destroy(d); mesh_destroy(e)}
  for v, i in d.vertices do testing.expect(t, v.position == e.vertices[i].position)
}

// Painting colours only the vertices within its range along the axis.
@(test)
test_paint_colours_a_range :: proc(t: ^testing.T) {
  rod := make_profile_lathe({{0, 0.5}, {0.5, 0.5}, {1, 0.5}}, 6)
  defer mesh_destroy(rod)
  hot := [4]f32{1, 0, 0, 1}
  painted := mesh_paint(rod, hot, .Y, 0.6, 1)
  defer mesh_destroy(painted)
  for v in painted.vertices do testing.expect(t, (v.color == hot) == (v.position.y >= 0.6 - 1e-4))
}

// A normalised mesh is centred with its longest side 1.
@(test)
test_normalise_fits_the_unit_box :: proc(t: ^testing.T) {
  rod := make_profile_lathe({{0, 0.5}, {4, 0.5}}, 6)
  defer mesh_destroy(rod)
  unit := mesh_normalise(rod)
  defer mesh_destroy(unit)
  box := aabb_from_vertices(unit.vertices)
  testing.expect(t, near(box.max.y, 0.5) && near(box.min.y, -0.5) && near(box.max.x, 0.125))
}

// A painted mesh splits by its paint's alpha: each triangle goes to the side all its corners are on.
@(test)
test_keep_alpha_splits_by_paint :: proc(t: ^testing.T) {
  rod := make_profile_lathe({{0, 0.5}, {0.5, 0.5}, {1, 0.5}}, 6, faceted = true)
  defer mesh_destroy(rod)
  painted := mesh_paint(rod, {1, 1, 1, 0}, .Y, 0, 0.5)
  defer mesh_destroy(painted)
  low, high := mesh_keep_alpha(painted, 0, 0.5), mesh_keep_alpha(painted, 0.5, 1)
  defer {mesh_destroy(low); mesh_destroy(high)}
  testing.expect(t, len(low.indices) > 0 && len(high.indices) > 0)
  testing.expect(t, len(low.indices) + len(high.indices) <= len(painted.indices))
  for i in high.indices do testing.expect(t, painted.vertices[i].color.a > 0.5)
}
