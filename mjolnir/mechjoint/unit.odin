package mechjoint

import "../geometry"
import "core:math"

// Unit is a block a part's shapes are made of; a shape's `param` shapes it: a wedge's or arc's taper, a cone's top radius, a pill ring's reach.
Unit :: enum u8 {
  BOX,
  WEDGE,
  CYLINDER,
  HALF_CYLINDER,
  QUARTER_CYLINDER,
  CONE,
  SPHERE,
  PILL_RING,
  BOWL,
}

// unit_mesh is the mesh of unit `u` at `param`, fitting a unit box (a round unit is a unit across and tall), so a node's scale is its size.
unit_mesh :: proc(u: Unit, param: f32) -> geometry.Mesh {
  mesh := made(u, clamp(param, 0, 1))
  across: [3]f32 = {0.5, 1, 0.5} if u in ROUND_UNITS else 0.5
  for &v in mesh.vertices do v.position *= across
  return mesh
}

@(private = "file")
ROUND_UNITS :: bit_set[Unit]{.CYLINDER, .HALF_CYLINDER, .QUARTER_CYLINDER, .CONE}

@(private = "file")
made :: proc(u: Unit, p: f32) -> geometry.Mesh {
  color := [4]f32{1, 1, 1, 1}
  switch u {
  case .BOX:
    return geometry.make_cube(color)
  case .WEDGE:
    return geometry.make_wedge(p, color)
  case .CYLINDER:
    return geometry.make_cylinder(segments = 24, height = 1, color = color)
  case .HALF_CYLINDER:
    return geometry.make_arc(16, math.PI, p, color)
  case .QUARTER_CYLINDER:
    return geometry.make_arc(10, math.PI / 2, p, color)
  case .CONE:
    return geometry.make_cone(segments = 24, height = 1, top_radius = p, color = color)
  case .SPHERE:
    return geometry.make_sphere(color = color)
  case .PILL_RING:
    return geometry.make_pill_ring(2 * p, color)
  case .BOWL:
    return geometry.make_bowl(color = color)
  }
  return {}
}
