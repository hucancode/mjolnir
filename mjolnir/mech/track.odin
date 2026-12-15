package mech

import "../geometry"
import "core:math"
import "core:math/linalg"
import "core:slice"

// Wave sways a chain riding a track in a travelling wave, the slither of a snake or a dragon: link k
// of n moves off the track by amplitude·(k/n)·sin(2π(waves·k/n − speed·t)), sideways by amplitude.x
// and up by amplitude.y, still at rest at the head, which keeps facing along the track, and widest at the tail.
Wave :: struct {
  amplitude:    [2]f32,
  waves, speed: f32,
}

// track_pin rides frames `chain` (head first, each the parent of the next) along `arc` with the head
// `head` along it, into `pins` (frames_world): every link sits on the track (a closed arc wraps), its
// links as long as at rest (`rest`, frames_world of a zero pose under the identity) times `scale`,
// each lying along the track from the link behind it with `up` above, swayed by `wave` at time t.
track_pin :: proc(rig: Rig, rest: []Mat, chain: []int, arc: geometry.Arc([3]f32), head, scale: f32, up: [3]f32, wave: Wave, t: f32, pins: []Mat) {
  n := len(chain)
  if n == 0 do return
  points := make([][3]f32, n, context.temp_allocator)
  s := head
  points[0] = track_at(arc, s)
  for k in 1 ..< n {
    s = march_back(arc, s, linalg.length(mat_position(rest[chain[k - 1]]) - mat_position(rest[chain[k]])) * scale)
    points[k] = track_at(arc, s)
  }
  straight := slice.clone(points, context.temp_allocator)
  for k in 0 ..< n {
    along := points[max(k - 1, 0)] - points[min(k + 1, n - 1)]
    side := linalg.normalize0(linalg.cross(up, along))
    u := f32(k) / f32(max(n - 1, 1))
    sway := math.sin(math.TAU * (wave.waves * u - wave.speed * t)) * u
    points[k] += (side * wave.amplitude.x + linalg.normalize0(up) * wave.amplitude.y) * sway
  }
  for i, k in chain {
    // a link lies from the one behind it to its own pivot, the last one along the link ahead
    back := min(k + 1, n - 1)
    front := max(back - 1, 0)
    line := straight if k == 0 else points
    ahead := line[front] - line[back]
    rest_ahead := mat_position(rest[chain[front]]) - mat_position(rest[chain[back]])
    turn := facing(ahead, up) * linalg.quaternion_inverse(facing(rest_ahead, {0, 1, 0}))
    _, q, sc := geometry.decompose_matrix(rest[i])
    pins[i] = linalg.matrix4_from_trs_f32(points[k], linalg.normalize(turn * q), sc * scale)
  }
}

// track_at is `arc` at `distance` along it, wrapping round a closed arc.
track_at :: proc(arc: geometry.Arc([3]f32), distance: f32) -> [3]f32 {
  total := geometry.arc_length(arc)
  d := distance - math.floor(distance / total) * total if arc.closed && total > 0 else distance
  return geometry.arc_sample_uniform(arc, d)
}

// march_back is how far along `arc` the point `dist` (straight line) behind the point at `s` lies.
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
facing :: proc(ahead, up: [3]f32) -> quaternion128 {
  fz := linalg.normalize0(ahead)
  fx := linalg.cross(up, fz)
  if linalg.length2(fx) < 1e-8 do fx = linalg.cross([3]f32{1, 0, 0}, fz)
  fx = linalg.normalize(fx)
  fy := linalg.cross(fz, fx)
  return linalg.normalize(linalg.quaternion_from_matrix3_f32(matrix[3, 3]f32{fx.x, fy.x, fz.x, fx.y, fy.y, fz.y, fx.z, fy.z, fz.z}))
}
