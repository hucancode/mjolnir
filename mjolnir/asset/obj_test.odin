#+build !js
#+private
package asset

import "../geometry"
import "core:testing"

// An .obj loads whatever its writer chose: a quad fanned into two triangles, a corner read by a
// negative index, a face without normals given its own.
@(test)
test_obj_loads_quads_negative_indices_and_missing_normals :: proc(t: ^testing.T) {
  source := `# a unit quad facing +Z and a triangle without normals
o quad
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
f 1/1/1 2/2/1 3/3/1 4/4/1
g tri
v 0 0 1
f -1 1 2
`
  mesh, ok := load_obj(transmute([]u8)source)
  defer geometry.mesh_destroy(mesh)
  testing.expect(t, ok)
  testing.expect_value(t, len(mesh.indices), 9)
  testing.expect_value(t, mesh.vertices[2].uv, [2]f32{1, 0})
  for v in mesh.vertices[:4] do testing.expect_value(t, v.normal, [3]f32{0, 0, 1})
  testing.expect_value(t, mesh.vertices[4].position, [3]f32{0, 0, 1})
  testing.expect(t, mesh.vertices[4].normal != {}, "a face without normals gets its own")
}

// A face naming a vertex that does not exist fails the load.
@(test)
test_obj_refuses_a_missing_vertex :: proc(t: ^testing.T) {
  source := "v 0 0 0\nv 1 0 0\nf 1 2 3\n"
  _, ok := load_obj(transmute([]u8)source)
  testing.expect(t, !ok)
}
