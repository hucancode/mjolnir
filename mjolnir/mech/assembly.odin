package mech

import "../geometry"
import "core:math"
import "core:math/ease"
import "core:math/linalg"
import "core:slice"

// A body assembles as u runs 0 → 1, and comes apart as it runs back (disassemble is assemble at 1 - u).
// Part by part, root first, each part a little after the one before it and the siblings staggered among themselves:
//   flight  the nodes of a part fly in from all around, tumbling, in world space, and settle at the part's park: in front of
//           its piece (along its normal), fixed in the world
//   seat    once the last node has parked, the whole part slides from the park into its seat in the parent's frame,
//           so it rides the body
// Every placement is a function of u alone, so the build scrubs both ways.
Assembly :: struct {
  // seconds of u's span each step takes: gathering spread over the depths, the stagger among sibling parts, a node's stagger
  // within its part and its jitter, its flight, its snap to the park, and the part's slide into its seat
  gather, sibling, stagger, jitter, fly, snap, seat: f32,
  // distances, times reach: a node's start from its part and where it slows to before snapping, and where the part parks
  scatter, standoff, park:                           [2]f32,
  // turns a flying node tumbles
  revs:                                              [2]f32,
  reach:                                             f32,
  // reassembling: how much of the cycle parts start spread over, and the shares of a part's own cycle spent leaving
  // for the new park and arriving from it
  lag, leave, arrive:                                f32,
}

ASSEMBLY :: Assembly {
  gather   = 0.7,
  sibling  = 0.2,
  stagger  = 0.08,
  jitter   = 0.03,
  fly      = 0.15,
  snap     = 0.1,
  seat     = 0.4,
  scatter  = {12, 24},
  standoff = {0.5, 1},
  park     = {3.6, 8.4},
  revs     = {0.75, 1.75},
  reach    = 1,
  lag      = 0.4,
  leave    = 0.2,
  arrive   = 0.3,
}

// assemble places every node into `out` while the body is u (0..1) assembled: `world` are the pieces now and `begun` the
// pieces when the build began. A part is a piece and the nodes following it.
assemble :: proc(rig: Rig, world, begun: []Mat, u: f32, a: Assembly, out: []Mat) {
  span := a.gather + a.sibling + a.stagger + a.jitter + a.fly + a.snap + a.seat
  x := u * span
  counts, ranks := part_ranks(rig)
  normals := part_normals(rig)
  levels := part_levels(rig, counts)
  for pc, i in rig.nodes {
    g := int(pc.piece)
    start := levels[g] * a.gather + hash01(g, 11) * a.sibling
    parked := start + a.stagger + a.jitter + a.fly + a.snap
    k := ease.cubic_in_out(clamp((x - parked) / a.seat, 0, 1))
    gathered := snapped(rig, begun, world, g, normals[g], k, a)
    t := x - start - ranks[i] * a.stagger - hash01(i, 1) * a.jitter
    out[i] = loose(gathered * pc.local, t, i, a)
  }
}

// reassemble places every node into `out` while the body is p (0..1) through coming apart and back together
// without a stop: each part leaves its seat in the pose `from` for the park there, flies straight to the park in front
// of its piece in the pose `to`, and slides into its seat from there. p of 0 is the body in `from`, and 1 in `to`.
reassemble :: proc(rig: Rig, from, to: []Mat, p: f32, a: Assembly, out: []Mat) {
  counts, ranks := part_ranks(rig)
  normals := part_normals(rig)
  levels := part_levels(rig, counts)
  for pc, i in rig.nodes {
    g := int(pc.piece)
    start := a.lag * (0.6 * levels[g] + 0.25 * hash01(g, 11) + 0.15 * ranks[i])
    t := clamp((p - start) / (1 - a.lag), 0, 1)
    leaving := snapped(rig, from, from, g, normals[g], 1 - ease.cubic_out(clamp(t / a.leave, 0, 1)), a)
    flying := blend(
      snapped(rig, from, from, g, normals[g], 0, a),
      snapped(rig, to, to, g, normals[g], 0, a),
      ease.cubic_in_out(clamp((t - a.leave) / (1 - a.leave - a.arrive), 0, 1)),
    )
    arriving := snapped(rig, to, to, g, normals[g], ease.cubic_in_out(clamp((t - 1 + a.arrive) / a.arrive, 0, 1)), a)
    placed := leaving if t < a.leave else flying if t < 1 - a.arrive else arriving
    out[i] = placed * pc.local
  }
}

// snapped is piece g k (0..1) of the way from its park to its seat, in the frame of its parent now: the park is set off
// from the piece along its normal as `parked` has it, fixed in the world, the seat is the piece in `seated`.
@(private = "file")
snapped :: proc(rig: Rig, parked, seated: []Mat, g: int, normal: [3]f32, k: f32, a: Assembly) -> Mat {
  away := linalg.matrix4_translate_f32(linalg.normalize0(mat_vector(parked[g], normal)) * pick(a.park, g, 22) * a.reach)
  at_park := linalg.inverse(parent_frame(rig, seated, g)) * away * parked[g]
  at_seat := linalg.inverse(parent_frame(rig, seated, g)) * seated[g]
  return parent_frame(rig, seated, g) * blend(at_park, at_seat, k)
}

@(private = "file")
parent_frame :: proc(rig: Rig, world: []Mat, g: int) -> Mat {
  parent := rig.pieces[g].parent
  return IDENTITY if parent < 0 else world[parent]
}

// part_levels is, per piece, how deep its part sits among the parts, 0 at the root to 1 at the deepest.
@(private = "file")
part_levels :: proc(rig: Rig, counts: []int) -> []f32 {
  n := len(rig.pieces)
  depths := make([]int, n, context.temp_allocator)
  held := make([dynamic]int, context.temp_allocator)
  for i in 0 ..< n {
    depths[i] = piece_depth(rig, i)
    if counts[i] > 0 do append(&held, depths[i])
  }
  slice.sort(held[:])
  steps := slice.unique(held[:])
  levels := make([]f32, n, context.temp_allocator)
  for d, i in depths do levels[i] = f32(slice.binary_search(steps, d) or_else 0) / f32(max(len(steps) - 1, 1))
  return levels
}

// blend is the pose k (0..1) of the way from `a` to `b`.
@(private = "file")
blend :: proc(a, b: Mat, k: f32) -> Mat {
  pa, qa, sa := geometry.decompose_matrix(a)
  pb, qb, sb := geometry.decompose_matrix(b)
  return linalg.matrix4_from_trs_f32(linalg.lerp(pa, pb, k), linalg.quaternion_slerp(qa, qb, k), linalg.lerp(sa, sb, k))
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
    tumble = linalg.quaternion_angle_axis_f32(spin(item) * pick(a.revs, item, 7) * math.TAU * (1 - f), tumble_axis(item))
  } else if t < a.fly + a.snap {
    dist = standoff * (1 - ease.back_out((t - a.fly) / a.snap))
  }
  at := mat_position(gathered) + scatter_direction(item) * dist
  m := linalg.matrix4_from_quaternion_f32(tumble) * gathered
  m[0, 3], m[1, 3], m[2, 3] = at.x, at.y, at.z
  return m
}

// part_ranks is, per piece, how many nodes follow it, and per node, where it stands among them (0..1).
@(private = "file")
part_ranks :: proc(rig: Rig) -> (counts: []int, ranks: []f32) {
  counts = make([]int, len(rig.pieces), context.temp_allocator)
  ranks = make([]f32, len(rig.nodes), context.temp_allocator)
  for n in rig.nodes do counts[n.piece] += 1
  seen := make([]int, len(rig.pieces), context.temp_allocator)
  for n, i in rig.nodes {
    ranks[i] = f32(seen[n.piece]) / f32(max(counts[n.piece] - 1, 1))
    seen[n.piece] += 1
  }
  return
}

// scatter_direction is the direction item `item` is thrown off in, always somewhat upward.
@(private = "file")
scatter_direction :: proc(item: int) -> [3]f32 {
  az := math.TAU * hash01(item, 2)
  dy := 0.25 + 0.7 * hash01(item, 3)
  s := math.sqrt(max(0, 1 - dy * dy))
  return {math.cos(az) * s, dy, math.sin(az) * s}
}

// tumble_axis is the axis item `item` tumbles about, and spin the way round.
@(private = "file")
tumble_axis :: proc(item: int) -> [3]f32 {
  ay := 2 * hash01(item, 8) - 1
  ring := math.sqrt(max(0, 1 - ay * ay))
  aa := math.TAU * hash01(item, 9)
  return {math.cos(aa) * ring, ay, math.sin(aa) * ring}
}

@(private = "file")
spin :: proc(item: int) -> f32 {
  return -1 if hash01(item, 6) < 0.5 else 1
}

// hash01 is a fixed 0..1 number of (i, salt).
@(private)
hash01 :: proc(i, salt: int) -> f32 {
  h := u32(i) * 374761393 + u32(salt) * 668265263
  h = (h ~ (h >> 13)) * 1274126177
  return f32(f64(h ~ (h >> 16)) / 4294967296)
}

@(private = "file")
pick :: proc(r: [2]f32, i, salt: int) -> f32 {
  return r[0] + (r[1] - r[0]) * hash01(i, salt)
}

// part_normals is, per piece, the way its part hangs from it (piece space): toward the middle of the nodes following it,
// down (-y) for a piece whose nodes sit on it.
@(private = "file")
part_normals :: proc(rig: Rig) -> [][3]f32 {
  out := make([][3]f32, len(rig.pieces), context.temp_allocator)
  for n in rig.nodes do out[n.piece] += mat_position(n.local)
  for &v in out do v = linalg.normalize(v) if linalg.length2(v) > 1e-8 else [3]f32{0, -1, 0}
  return out
}
