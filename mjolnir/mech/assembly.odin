package mech

import "../geometry"
import "core:math"
import "core:math/ease"
import "core:math/linalg"
import "core:slice"

// A body assembles in two stages as u runs 0 → 1, and comes apart as it runs back:
//   gather  part by part, root first (each part `gather`·level/levels in, a level being one depth of the body), the nodes of a part fly
//           in from all around, tumbling, and snap together where the part parks: in front of where
//           it sat (its bone, along its normal) when the build began, fixed in the world however
//           the body moves on meanwhile
//   home    the gathered part flies free from where it parked toward the dock in front of its bone
//           on the live body, set off by a kick to one side, then slides in along its normal,
//           settling its turn on the way
// Only once seated does a node ride the body. Every placement is a function of u alone, so the
// build scrubs both ways.
Assembly :: struct {
  // seconds of u's span each step takes: gathering spread over the depths, a node's stagger
  // within its part and its jitter, its flight, its snap, and the part's flight home
  gather, stagger, jitter, fly, snap, travel: f32,
  // the share of the flight home spent reaching the dock, and of that spent settling the turn
  approach, align:                            f32,
  // distances, times reach: a node's start from its part and where it slows to before snapping,
  // where the part parks and docks
  scatter, standoff, park, dock:              [2]f32,
  // turns a flying node tumbles, and how far the kick throws a part off its line home
  revs, kick:                                 [2]f32,
  reach:                                      f32,
  // reassembling: how much of the cycle nodes start spread over, and the shares of a node's own cycle spent leaving
  // for the park and arriving from the new one
  lag, leave, arrive:                         f32,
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
  lag      = 0.25,
  leave    = 0.2,
  arrive   = 0.2,
}

// assemble places every node into `out` while the body is u (0..1) assembled: `live` are the nodes
// assembled (nodes_world) on bones `world`, and `begun` the bones when the build began. A part is a bone and the nodes
// following it; a node not yet flying hangs at its scatter distance from where its part will park, ready for the build.
assemble :: proc(rig: Rig, world, live, begun: []Mat, u: f32, a: Assembly, out: []Mat) {
  span := a.gather + a.stagger + a.jitter + a.fly + a.snap + a.travel
  x := u * span
  n := len(rig.bones)
  depths := make([]int, n, context.temp_allocator)
  counts := make([]int, n, context.temp_allocator)
  normals := part_normals(rig)
  for p in rig.nodes do counts[p.bone] += 1
  held := make([dynamic]int, context.temp_allocator)
  for i in 0 ..< n {
    depths[i] = bone_depth(rig, i)
    if counts[i] > 0 do append(&held, depths[i])
  }
  levels := make([]f32, n, context.temp_allocator)
  slice.sort(held[:])
  steps := slice.unique(held[:])
  for d, i in depths do levels[i] = f32(slice.binary_search(steps, d) or_else 0) / f32(max(len(steps) - 1, 1))
  parked := make([]Mat, n, context.temp_allocator)
  flying := make([]Mat, n, context.temp_allocator)
  homing := make([]f32, n, context.temp_allocator)
  for i in 0 ..< n do if counts[i] > 0 {
    then := begun[i]
    start := levels[i] * a.gather
    p := pick(a.park, i, 22) * a.reach
    parked[i] = linalg.matrix4_translate_f32(linalg.normalize0(mat_vector(then, normals[i])) * p) * then
    homing[i] = (x - (start + a.stagger + a.jitter + a.fly + a.snap)) / a.travel
    flying[i] = home(parked[i], world[i], linalg.normalize0(mat_vector(world[i], normals[i])), clamp(homing[i], 0, 1), i, a)
  }
  ranks := make([]int, n, context.temp_allocator)
  for pc, i in rig.nodes {
    g := int(pc.bone)
    rank := f32(ranks[g]) / f32(max(counts[g] - 1, 1))
    ranks[g] += 1
    rel := linalg.inverse(world[g]) * live[i]
    item := i
    t := x - levels[g] * a.gather - rank * a.stagger - hash01(item, 1) * a.jitter
    gathered := (parked[g] if homing[g] <= 0 else flying[g]) * rel
    out[i] = loose(gathered, t, item, a)
    if homing[g] >= 1 do out[i] = live[i]
  }
}

// reassemble places every node into `out` while the body is p (0..1) through coming apart and back together
// without a stop: each node leaves its seat to the park it had when the cycle began, flies on one curve through a
// scatter point to the park in front of its bone now, and snaps into its seat from there. A node that is out keeps
// the turn its bone had when the cycle began and follows only where the bone goes: the body turning under it turns
// it only as it seats. p of 0 and 1 are both the body itself. `begun` are the bones when the cycle began.
reassemble :: proc(rig: Rig, world, live, begun: []Mat, p: f32, a: Assembly, out: []Mat) {
  n := len(rig.bones)
  depths := make([]int, n, context.temp_allocator)
  for i in 0 ..< n do depths[i] = bone_depth(rig, i)
  deepest := f32(max(slice.max(depths), 1))
  counts := make([]int, n, context.temp_allocator)
  for pc in rig.nodes do counts[pc.bone] += 1
  normals := part_normals(rig)
  ranks := make([]int, n, context.temp_allocator)
  for pc, i in rig.nodes {
    g := int(pc.bone)
    rank := f32(ranks[g]) / f32(max(counts[g] - 1, 1))
    ranks[g] += 1
    start := a.lag * (0.5 * f32(depths[g]) / deepest + 0.3 * rank + 0.2 * hash01(i, 1))
    t := clamp((p - start) / (1 - a.lag), 0, 1)
    rel := linalg.inverse(world[g]) * live[i]
    away := pick(a.park, g, 22) * a.reach
    leaves := linalg.matrix4_translate_f32(linalg.normalize0(mat_vector(begun[g], normals[g])) * away) * begun[g] * rel
    seat := begun[g]
    seat[0, 3], seat[1, 3], seat[2, 3] = world[g][0, 3], world[g][1, 3], world[g][2, 3]
    arrives := linalg.matrix4_translate_f32(linalg.normalize0(mat_vector(seat, normals[g])) * away) * seat * rel
    switch {
    case t < a.leave:
      out[i] = blend(live[i], leaves, ease.cubic_out(t / a.leave))
    case t < 1 - a.arrive:
      k := (t - a.leave) / (1 - a.leave - a.arrive)
      out[i] = fly(leaves, arrives, k, i, a)
    case:
      out[i] = blend(live[i], arrives, 1 - ease.back_out((t - 1 + a.arrive) / a.arrive))
    }
  }
}

// fly is the placement k (0..1) of the way along one curve from `from` to `to` that passes a scatter point halfway,
// tumbling whole turns on the way.
@(private = "file")
fly :: proc(from, to: Mat, k: f32, item: int, a: Assembly) -> Mat {
  az := math.TAU * hash01(item, 2)
  dy := 0.25 + 0.7 * hash01(item, 3)
  s := math.sqrt(max(0, 1 - dy * dy))
  ends := (mat_position(from) + mat_position(to)) / 2
  through := ends + [3]f32{math.cos(az) * s, dy, math.sin(az) * s} * pick(a.scatter, item, 4) * a.reach
  control := 2 * through - ends
  one := 1 - k
  at := one * one * mat_position(from) + 2 * one * k * control + k * k * mat_position(to)
  m := blend(from, to, ease.cubic_in_out(k))
  revs := math.round(pick(a.revs, item, 7)) * (-1 if hash01(item, 6) < 0.5 else 1)
  ay := 2 * hash01(item, 8) - 1
  ring := math.sqrt(max(0, 1 - ay * ay))
  aa := math.TAU * hash01(item, 9)
  tumble := linalg.quaternion_angle_axis_f32(revs * math.TAU * ease.cubic_in_out(k), {math.cos(aa) * ring, ay, math.sin(aa) * ring})
  m = linalg.matrix4_from_quaternion_f32(tumble) * m
  m[0, 3], m[1, 3], m[2, 3] = at.x, at.y, at.z
  return m
}

// blend is the pose k (0..1) of the way from `a` to `b`.
@(private = "file")
blend :: proc(a, b: Mat, k: f32) -> Mat {
  pa, qa, sa := geometry.decompose_matrix(a)
  pb, qb, sb := geometry.decompose_matrix(b)
  return linalg.matrix4_from_trs_f32(linalg.lerp(pa, pb, k), linalg.quaternion_slerp(qa, qb, k), linalg.lerp(sa, sb, k))
}

// home is where a part flies on its way home, h (0..1) of the way from `parked` to its bone.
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

// loose is a node of a gathered part (`gathered`) t into its own flight: from far off, tumbling, to a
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

// part_normals is, per bone, the way its part hangs from it (bone space): toward the middle of the nodes following it,
// down (-y) for a bone whose nodes sit on it.
@(private = "file")
part_normals :: proc(rig: Rig) -> [][3]f32 {
  out := make([][3]f32, len(rig.bones), context.temp_allocator)
  for n in rig.nodes do out[n.bone] += mat_position(transmute(Mat)n.local)
  for &v in out do v = linalg.normalize(v) if linalg.length2(v) > 1e-8 else [3]f32{0, -1, 0}
  return out
}
