package mech

import "../geometry"
import "core:math"
import "core:math/linalg"

// track_pin rides pieces `chain` (a root piece, then each the child of the one before) along `arc` with the head
// `head` along it, into `local` (pieces_local's): every link sits on the track (a closed arc wraps), its
// links as long as at rest (`rest`, pieces_world of the base pose under the identity) times `scale`,
// each lying along the track from the link behind it with `up` above.
track_pin :: proc(rest: []Mat, chain: []int, arc: geometry.Arc([3]f32), head, scale: f32, up: [3]f32, local: []Mat) {
  n := len(chain)
  if n == 0 do return
  points := make([][3]f32, n, context.temp_allocator)
  s := head
  points[0] = track_at(arc, s)
  for k in 1 ..< n {
    s = march_back(arc, s, linalg.length(mat_position(rest[chain[k - 1]]) - mat_position(rest[chain[k]])) * scale)
    points[k] = track_at(arc, s)
  }
  parent := IDENTITY
  for i, k in chain {
    // a link lies from the one behind it to its own pivot, the last one along the link ahead
    back := min(k + 1, n - 1)
    front := max(back - 1, 0)
    ahead := points[front] - points[back]
    rest_ahead := mat_position(rest[chain[front]]) - mat_position(rest[chain[back]])
    turn := facing(ahead, up) * linalg.quaternion_inverse(facing(rest_ahead, {0, 1, 0}))
    _, q, sc := geometry.decompose_matrix(rest[i])
    world := linalg.matrix4_from_trs_f32(points[k], linalg.normalize(turn * q), sc * scale)
    local[i] = linalg.inverse(parent) * world
    parent = world
  }
}

// track_at is `arc` at `distance` along it, wrapping round a closed arc.
@(private)
track_at :: proc(arc: geometry.Arc([3]f32), distance: f32) -> [3]f32 {
  total := geometry.arc_length(arc)
  d := distance - math.floor(distance / total) * total if arc.closed && total > 0 else distance
  return geometry.arc_sample_uniform(arc, d)
}

// march_back is how far along `arc` the point `dist` (straight line) behind the point at `s` lies.
@(private)
march_back :: proc(arc: geometry.Arc([3]f32), s, dist: f32) -> f32 {
  if dist <= 1e-9 do return s
  anchor := track_at(arc, s)
  chord :: proc(arc: geometry.Arc([3]f32), s, k: f32, anchor: [3]f32) -> f32 {
    return linalg.length(track_at(arc, s - k) - anchor)
  }
  total := max(geometry.arc_length(arc), dist)
  lo := dist
  if chord(arc, s, lo, anchor) >= dist - 1e-9 do return s - lo
  hi, step := lo, max(dist * 0.25, total / 1500)
  for hi < total * 0.5 {
    hi = min(total * 0.5, hi + step)
    if chord(arc, s, hi, anchor) >= dist do break
    step *= 2
  }
  for _ in 0 ..< 24 {
    m := (lo + hi) / 2
    if chord(arc, s, m, anchor) < dist do lo = m
    else do hi = m
  }
  return s - (lo + hi) / 2
}

// facing is the turn taking +z along `ahead` with +y toward `up`.
@(private)
facing :: proc(ahead, up: [3]f32) -> quaternion128 {
  fz := linalg.normalize0(ahead)
  fx := linalg.cross(up, fz)
  if linalg.length2(fx) < 1e-8 do fx = linalg.cross([3]f32{1, 0, 0}, fz)
  fx = linalg.normalize(fx)
  fy := linalg.cross(fz, fx)
  return linalg.normalize(linalg.quaternion_from_matrix3_f32(matrix[3, 3]f32{fx.x, fy.x, fz.x, fx.y, fy.y, fz.y, fx.z, fy.z, fz.z}))
}
