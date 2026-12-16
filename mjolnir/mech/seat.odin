package mech

import "core:math"
import "core:math/linalg"

@(private = "file")
SEAT_STEP :: 0.002

@(private = "file")
SEAT_TRIES :: 4000

@(private)
seat :: proc(p: ^Part) {
  discs := on_disc(p^)
  over := math.max(0, shapes_top(p^) - p.length) * f32(int(discs))
  for &s in p.shapes do s.position.y -= over
  for &s in p.slots do s.position.y -= over
  if discs do for &s in p.slots do s.position = surface_along(p^, s.position, s.normal)
}

@(private = "file")
shapes_top :: proc(p: Part) -> f32 {
  top := -math.INF_F32
  for s in p.shapes {
    centre, turn, size := shape_place(p, s)
    reach := linalg.vector_dot(linalg.abs(linalg.matrix3_from_quaternion(turn)[1]), size / 2)
    top = math.max(top, centre.y + reach, (reach - centre.y) if s.mirror == .Y else -math.INF_F32)
  }
  return top
}

@(private = "file")
surface_along :: proc(p: Part, at, normal: [3]f32) -> [3]f32 {
  step := linalg.normalize0(normal) * SEAT_STEP
  within := at
  for _ in 0 ..< SEAT_TRIES do if !inside_any(p, within) do within -= step
  if !inside_any(p, within) do return at
  for _ in 0 ..< SEAT_TRIES do if inside_any(p, within) do within += step
  return within
}

@(private = "file")
inside_any :: proc(p: Part, at: [3]f32) -> bool {
  for s in p.shapes {
    mirrored := plane_mirror(s.mirror).reflect * at
    if inside(p, s, at) || inside(p, s, mirrored) do return true
  }
  return false
}

@(private = "file")
ROUND := [Unit][3]f32 {
  .BOX              = {},
  .WEDGE            = {},
  .CYLINDER         = {1, 0, 1},
  .HALF_CYLINDER    = {1, 0, 1},
  .QUARTER_CYLINDER = {1, 0, 1},
  .CONE             = {1, 0, 1},
  .SPHERE           = {1, 1, 1},
  .PILL_RING        = {},
}

@(private = "file")
inside :: proc(p: Part, s: Shape, at: [3]f32) -> bool {
  centre, turn, size := shape_place(p, s)
  local := linalg.mul(linalg.quaternion_inverse(turn), at - centre) / (size / 2)
  ellipse := linalg.vector_dot(local * local, ROUND[s.unit])
  return math.max(abs(local.x), abs(local.y), abs(local.z)) < 1 && ellipse < 1
}

@(private)
seat_slot :: proc(holder: Part, s: Slot, child: Part) -> [3]f32 {
  return surface_along(holder, s.position, s.normal) if on_disc(child) else s.position
}

@(private = "file")
on_disc :: proc(p: Part) -> bool {
  for j in p.joints do if j.kind == .DISC do return true
  return false
}
