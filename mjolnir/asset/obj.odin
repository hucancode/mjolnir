package asset

import "../geometry"
import "core:strconv"
import "core:strings"

// load_obj reads a Wavefront .obj held in memory into one mesh: every object and group joined,
// polygons fanned into triangles, a corner's position/uv/normal indices (1-based, or negative
// from the end) each made a vertex. Faces without normals get their face normal; materials are
// ignored. Free with geometry.mesh_destroy.
load_obj :: proc(bytes: []u8) -> (mesh: geometry.Mesh, ok: bool) #optional_ok {
  positions := make([dynamic][3]f32, context.temp_allocator)
  uvs := make([dynamic][2]f32, context.temp_allocator)
  normals := make([dynamic][3]f32, context.temp_allocator)
  vertices := make([dynamic]geometry.Vertex)
  indices := make([dynamic]u32)
  text := string(bytes)
  for line in strings.split_lines_iterator(&text) {
    fields := strings.fields(strings.trim_space(line), context.temp_allocator)
    if len(fields) == 0 do continue
    switch fields[0] {
    case "v":
      append(&positions, read_floats3(fields[1:]))
    case "vn":
      append(&normals, read_floats3(fields[1:]))
    case "vt":
      uv := read_floats3(fields[1:])
      append(&uvs, [2]f32{uv.x, 1 - uv.y})
    case "f":
      if len(fields) < 4 do continue
      base := u32(len(vertices))
      for corner in fields[1:] {
        refs := strings.split(corner, "/", context.temp_allocator)
        v := geometry.Vertex{color = {1, 1, 1, 1}}
        p := resolve(refs, 0, len(positions))
        if p < 0 {
          delete(vertices)
          delete(indices)
          return {}, false
        }
        v.position = positions[p]
        if t := resolve(refs, 1, len(uvs)); t >= 0 do v.uv = uvs[t]
        if n := resolve(refs, 2, len(normals)); n >= 0 do v.normal = normals[n]
        append(&vertices, v)
      }
      corners := u32(len(fields) - 1)
      for k in 1 ..< corners - 1 do append(&indices, base, base + k, base + k + 1)
      a, b, c := vertices[base].position, vertices[base + 1].position, vertices[base + 2].position
      face := geometry.calc_tri_normal(a, b, c)
      for &v in vertices[base:] do if v.normal == {} do v.normal = face
    }
  }
  return geometry.make_mesh(vertices[:], indices[:]), len(indices) > 0
}

@(private = "file")
read_floats3 :: proc(fields: []string) -> (out: [3]f32) {
  for f, k in fields[:min(len(fields), 3)] do out[k], _ = strconv.parse_f32(f)
  return
}

// resolve reads reference k of a face corner (1-based, negative from the end) into an index
// into a list of `count`, -1 when it is absent or out of range.
@(private = "file")
resolve :: proc(refs: []string, k, count: int) -> int {
  if k >= len(refs) || refs[k] == "" do return -1
  i, ok := strconv.parse_int(refs[k])
  if !ok do return -1
  index := i - 1 if i > 0 else count + i
  return index if index >= 0 && index < count else -1
}
