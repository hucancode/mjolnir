package mech

import "../geometry"
import "core:math"
import "core:math/ease"
import "core:math/linalg"

// A body assembles in two stages as u runs 0 → 1, and comes apart as it runs back:
//   gather  part by part, root first (each group `gather`·depth/deepest in), the pieces of a part fly
//           in from all around, tumbling, and snap together where the part parks: in front of where
//           it sat (its frame, along its normal) when the build began, fixed in the world however
//           the body moves on meanwhile
//   home    the gathered part flies free from where it parked toward the dock in front of its frame
//           on the live body, set off by a kick to one side, then slides in along its normal,
//           settling its turn on the way
// Only once seated does a piece ride the body. Every placement is a function of u alone, so the
// build scrubs both ways.
Assembly :: struct {
  // seconds of u's span each step takes: gathering spread over the depths, a piece's stagger
  // within its part and its jitter, its flight, its snap, and the part's flight home
  gather, stagger, jitter, fly, snap, travel: f32,
  // the share of the flight home spent reaching the dock, and of that spent settling the turn
  approach, align:                            f32,
  // distances, times reach: a piece's start from its part and where it slows to before snapping,
  // where the part parks and docks
  scatter, standoff, park, dock:              [2]f32,
  // turns a flying piece tumbles, and how far the kick throws a part off its line home
  revs, kick:                                 [2]f32,
  reach:                                      f32,
}

ASSEMBLY :: Assembly {
  gather   = 0.7,
  stagger  = 0.08,
  jitter   = 0.03,
  fly      = 0.15,
  snap     = 0.1,
  travel   = 0.4,
  approach = 0.72,
  align    = 0.8,
  scatter  = {12, 24},
  standoff = {0.5, 1},
  park     = {3.6, 8.4},
  dock     = {2.4, 5.6},
  revs     = {0.75, 1.75},
  kick     = {0.35, 0.8},
  reach    = 1,
}

// assemble places every piece into `out` while the body is u (0..1) assembled: `live` are the pieces
// assembled (pieces_world) on frames `world`, and `begun` the frames when the build began. A piece not
// yet flying is placed nowhere (a zero placement).
assemble :: proc(rig: Rig, world, live, begun: []Mat, u: f32, a: Assembly, out: []Mat) {
  span := a.gather + a.stagger + a.jitter + a.fly + a.snap + a.travel
  x := u * span
  deepest := 1
  depths := make([]int, len(rig.groups), context.temp_allocator)
  counts := make([]int, len(rig.groups), context.temp_allocator)
  for g, i in rig.groups {
    depths[i] = frame_depth(rig, int(g.frame))
    deepest = max(deepest, depths[i])
  }
  for p in rig.pieces do counts[p.group] += 1
  parked := make([]Mat, len(rig.groups), context.temp_allocator)
  flying := make([]Mat, len(rig.groups), context.temp_allocator)
  homing := make([]f32, len(rig.groups), context.temp_allocator)
  for g, i in rig.groups {
    then := begun[g.frame]
    start := f32(depths[i]) / f32(deepest) * a.gather
    p := pick(a.park, i, 22) * a.reach
    parked[i] = linalg.matrix4_translate_f32(linalg.normalize0(mat_vector(then, g.normal)) * p) * then
    homing[i] = (x - (start + a.stagger + a.jitter + a.fly + a.snap)) / a.travel
    flying[i] = home(parked[i], world[g.frame], linalg.normalize0(mat_vector(world[g.frame], g.normal)), clamp(homing[i], 0, 1), i, a)
  }
  ranks := make([]int, len(rig.groups), context.temp_allocator)
  for pc, i in rig.pieces {
    g := int(pc.group)
    rank := f32(ranks[g]) / f32(max(counts[g] - 1, 1))
    ranks[g] += 1
    rel := linalg.inverse(begun[rig.groups[g].frame]) * begun[pc.frame] * pc.local
    item := i
    t := x - f32(depths[g]) / f32(deepest) * a.gather - rank * a.stagger - hash01(item, 1) * a.jitter
    gathered := (parked[g] if homing[g] <= 0 else flying[g]) * rel
    out[i] = loose(gathered, t, item, a)
    if homing[g] >= 1 do out[i] = live[i]
    if t <= 0 do out[i] = {}
  }
}

// home is where a part flies on its way home, h (0..1) of the way from `parked` to its frame.
@(private = "file")
home :: proc(parked, frame: Mat, normal: [3]f32, h: f32, g: int, a: Assembly) -> Mat {
  from, from_turn, scale := geometry.decompose_matrix(parked)
  seat, turn, _ := geometry.decompose_matrix(frame)
  dock := seat + normal * pick(a.dock, g, 25) * a.reach
  position: [3]f32
  if h < a.approach {
    k := h / a.approach
    reach := linalg.length(dock - from)
    mix := pick(a.kick, g, 42)
    out := linalg.normalize0(linalg.normalize0(lateral(normal, math.TAU * hash01(g, 27))) * mix + normal * (1 - mix))
    position = hermite(from, out * reach, dock, -normal * reach, k)
  } else {
    position = seat + normal * pick(a.dock, g, 25) * a.reach * (1 - ease.cubic_in_out((h - a.approach) / (1 - a.approach)))
  }
  settle := ease.cubic_in_out(min(1, h / (a.align * a.approach)))
  return linalg.matrix4_from_trs_f32(position, linalg.quaternion_slerp(from_turn, turn, settle), scale)
}

// loose is a piece of a gathered part (`gathered`) t into its own flight: from far off, tumbling, to a
// standoff, then snapping in.
@(private = "file")
loose :: proc(gathered: Mat, t: f32, item: int, a: Assembly) -> Mat {
  standoff := pick(a.standoff, item, 5) * a.reach
  dist: f32
  tumble := linalg.QUATERNIONF32_IDENTITY
  if t < a.fly {
    f := ease.cubic_in_out(max(t, 0) / a.fly)
    dist = standoff + (pick(a.scatter, item, 4) * a.reach - standoff) * (1 - f)
    revs := (-1 if hash01(item, 6) < 0.5 else 1) * pick(a.revs, item, 7)
    ay := 2 * hash01(item, 8) - 1
    ring := math.sqrt(max(0, 1 - ay * ay))
    aa := math.TAU * hash01(item, 9)
    tumble = linalg.quaternion_angle_axis_f32(revs * math.TAU * (1 - f), {math.cos(aa) * ring, ay, math.sin(aa) * ring})
  } else if t < a.fly + a.snap {
    dist = standoff * (1 - ease.back_out((t - a.fly) / a.snap))
  }
  az := math.TAU * hash01(item, 2)
  dy := 0.25 + 0.7 * hash01(item, 3)
  s := math.sqrt(max(0, 1 - dy * dy))
  at := mat_position(gathered) + [3]f32{math.cos(az) * s, dy, math.sin(az) * s} * dist
  m := linalg.matrix4_from_quaternion_f32(tumble) * gathered
  m[0, 3], m[1, 3], m[2, 3] = at.x, at.y, at.z
  return m
}

@(private = "file")
hermite :: proc(p0, v0, p1, v1: [3]f32, t: f32) -> [3]f32 {
  t2, t3 := t * t, t * t * t
  return (2 * t3 - 3 * t2 + 1) * p0 + (t3 - 2 * t2 + t) * v0 + (-2 * t3 + 3 * t2) * p1 + (t3 - t2) * v1
}

@(private = "file")
lateral :: proc(n: [3]f32, az: f32) -> [3]f32 {
  t1, t2 := geometry.tangent_basis(n)
  return t1 * math.cos(az) + t2 * math.sin(az)
}

// hash01 is a fixed 0..1 number of (i, salt).
hash01 :: proc(i, salt: int) -> f32 {
  h := u32(i) * 374761393 + u32(salt) * 668265263
  h = (h ~ (h >> 13)) * 1274126177
  return f32(f64(h ~ (h >> 16)) / 4294967296)
}

@(private = "file")
pick :: proc(r: [2]f32, i, salt: int) -> f32 {
  return r[0] + (r[1] - r[0]) * hash01(i, salt)
}
