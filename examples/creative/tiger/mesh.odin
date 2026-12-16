package main

import "core:math"
import "core:math/linalg"
import rig "mjolnir/mech"
import "mjolnir/geometry"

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
    return make_arc(16, math.PI, p, color)
  case .QUARTER_CYLINDER:
    return make_arc(10, math.PI / 2, p, color)
  case .CONE:
    return geometry.make_cone(segments = 24, height = 1, top_radius = p, color = color)
  case .SPHERE:
    return geometry.make_sphere(color = color)
  case .PILL_RING:
    return make_pill_ring(2 * p, color)
  }
  return {}
}

@(private)
make_pill_ring :: proc(reach: f32, color: [4]f32) -> geometry.Mesh {
  PILL_BEND :: 0.72
  PILL_TUBE :: 0.28
  SIDES :: 12
  tube: [SIDES + 1]geometry.ProfilePoint
  for &p, side in tube {
    phi := -2 * math.PI * f32(side) / SIDES
    n := [2]f32{math.cos(phi), math.sin(phi)}
    p = {{PILL_BEND, 0} + PILL_TUBE * n, n, f32(side) / SIDES}
  }
  strips := [1][]geometry.ProfilePoint{tube[:]}
  end := geometry.make_lathe(strips[:], 16, math.PI, color)
  geometry.mesh_transform(end, {rotation = linalg.quaternion_angle_axis_f32(math.PI / 2, {1, 0, 0}), scale = 1})
  side := geometry.make_cylinder(segments = SIDES, height = 2 * reach, radius = PILL_TUBE, color = color, caps = false)
  turn := linalg.quaternion_angle_axis_f32(math.PI, {0, 0, 1})
  parts := [4]geometry.Mesh{end, end, side, side}
  places := [4]geometry.Transform {
    {position = {0, -reach, 0}, rotation = 1, scale = 1},
    {position = {0, reach, 0}, rotation = turn, scale = 1},
    {position = {PILL_BEND, 0, 0}, rotation = 1, scale = 1},
    {position = {-PILL_BEND, 0, 0}, rotation = 1, scale = 1},
  }
  out := geometry.mesh_merge(parts[:], places[:])
  geometry.mesh_destroy(end)
  geometry.mesh_destroy(side)
  return out
}

@(private)
make_arc :: proc(segments: u32, arc, taper: f32, color: [4]f32) -> geometry.Mesh {
  top_r := 1 - taper
  slope := [2]f32{1, taper} / math.sqrt(1 + taper * taper)
  side := [2]geometry.ProfilePoint{{{top_r, 0.5}, slope, 0}, {{1, -0.5}, slope, 1}}
  top := [2]geometry.ProfilePoint{{{0, 0.5}, {0, 1}, 0}, {{top_r, 0.5}, {0, 1}, 0}}
  bottom := [2]geometry.ProfilePoint{{{1, -0.5}, {0, -1}, 0}, {{0, -0.5}, {0, -1}, 0}}
  strips := [3][]geometry.ProfilePoint{side[:], bottom[:], top[:]}
  return geometry.make_lathe(strips[:3 if top_r > 0 else 2], segments, arc, color, close = true)
}

mech_mesh :: proc(m: Mech, placed: []rig.Mat) -> geometry.Mesh {
  Key :: struct {
    unit: int,
    glow: bool,
  }
  meshes := make(map[Key]geometry.Mesh, context.temp_allocator)
  parts := make([]geometry.Mesh, len(m.body.pieces), context.temp_allocator)
  places := make([]geometry.Transform, len(m.body.pieces), context.temp_allocator)
  for p, i in m.body.pieces {
    key := Key{int(p.unit), p.glow > 0}
    if key not_in meshes do meshes[key] = unit_mesh(m.units[key.unit].unit, m.units[key.unit].param, key.glow)
    parts[i] = meshes[key]
    at, turn, scale := geometry.decompose_matrix(placed[i])
    places[i] = {at, turn, scale}
  }
  out := geometry.mesh_merge(parts, places)
  for _, u in meshes do geometry.mesh_destroy(u)
  return out
}
