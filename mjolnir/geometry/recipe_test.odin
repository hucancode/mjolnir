#+build !js
#+private
package geometry

import "core:testing"

// A recipe builds its last node from the earlier ones: a jittered stick of rigged links with a
// head bound past its last joint, the same every time for one seed.
@(test)
test_recipe_builds_a_chain_with_a_head :: proc(t: ^testing.T) {
  nodes := []RecipeNode {
    {op = .LATHE, points = {{0, 0.3}, {0.5, 0.5}, {1, 0.3}}, count = 6},
    {op = .ARRAY, inputs = {0}, count = 5, position = {0, 1.1, 0}, scale = {0.9, 0.9, 0.9}, values = {1, 0, 0, 0}},
    {op = .SPHERE, count = 8},
    {op = .TRANSFORM, inputs = {2}, position = {0, 5, 0}},
    {op = .BIND, inputs = {3}, count = 5},
    {op = .MERGE, inputs = {1, 4}},
    {op = .JITTER, inputs = {5}, axis = .Y, values = {0.2, 0, 0, 0}},
  }
  a, ok := recipe_build({seed = 9, nodes = nodes})
  defer mesh_destroy(a)
  testing.expect(t, ok)
  testing.expect_value(t, mesh_joint_count(a), 6)
  b, _ := recipe_build({seed = 9, nodes = nodes})
  defer mesh_destroy(b)
  for v, i in a.vertices do testing.expect(t, v.position == b.vertices[i].position)
}

// A model node takes a mesh the caller loaded.
@(test)
test_recipe_reads_given_models :: proc(t: ^testing.T) {
  cube := make_cube()
  defer mesh_destroy(cube)
  mesh, ok := recipe_build({nodes = {{op = .MODEL, count = 0}, {op = .TRANSFORM, inputs = {0}, scale = {2, 2, 2}}}}, {cube})
  defer mesh_destroy(mesh)
  testing.expect(t, ok)
  testing.expect_value(t, aabb_from_vertices(mesh.vertices).max, [3]f32{2, 2, 2})
}

// A recipe is refused when a node reads a later node, takes the wrong number of inputs or names
// a model it was not given.
@(test)
test_recipe_check_refuses_bad_recipes :: proc(t: ^testing.T) {
  forward := []RecipeNode{{op = .TRANSFORM, inputs = {1}}, {op = .BOX}}
  missing := []RecipeNode{{op = .BOX}, {op = .MERGE}}
  model := []RecipeNode{{op = .MODEL, count = 1}}
  for nodes, k in ([3][]RecipeNode{forward, missing, model}) {
    err, ok := recipe_check({nodes = nodes}, 1)
    testing.expectf(t, !ok, "recipe %d refused", k)
    testing.expect(t, err.message != "")
  }
  _, ok := recipe_build({nodes = forward})
  testing.expect(t, !ok)
}

// A torus node is a ring: as far across as twice its radius plus its tube, and as thin as its tube.
@(test)
test_recipe_torus_is_a_ring :: proc(t: ^testing.T) {
  mesh, ok := recipe_build({nodes = {{op = .TORUS, count = 16, values = {0.2, 0, 0, 0}}}})
  defer mesh_destroy(mesh)
  testing.expect(t, ok)
  box := aabb_from_vertices(mesh.vertices)
  testing.expect(t, abs(box.max.x - 1.2) < 1e-3)
  testing.expect(t, abs(box.max.z - 0.2) < 1e-3)
}
