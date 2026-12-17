package mech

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
}

// unit_mesh is the mesh of unit `u` at `param`, unit-sized (see unit_scale); `glow` lights its vertices.
unit_mesh :: proc(u: Unit, param: f32, glow: bool) -> geometry.Mesh {
  color := [4]f32{1, 1, 1, 1 if glow else 0}
  p := clamp(param, 0, 1)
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
  }
  return {}
}

// unit_scale is the scale that makes unit `u`'s mesh `size` across: boxes, wedges, spheres and rings are 2 across, the
// round units 2 wide and 1 tall.
unit_scale :: proc(u: Unit, size: [3]f32) -> [3]f32 {
  switch u {
  case .BOX, .WEDGE, .SPHERE, .PILL_RING:
  case .CYLINDER, .HALF_CYLINDER, .QUARTER_CYLINDER, .CONE:
    return {size.x / 2, size.y, size.z / 2}
  }
  return size / 2
}
