package mech

import "core:math/linalg"
import "core:mem/virtual"
import "../geometry"
import "../mechjoint"

// Fault is how a rig fails its mechanics (rig_check):
//
//   UNSHOWN     nothing drawn sits on a free piece's pivot, where a joint has a face to stand on (a detached piece, or one a control steers, has no joint).
//   FLOATING    a node touches nothing joined to the body.
//   BLOCKED     turning or sliding a free axis toward its stop drives its piece's nodes into its holder's before the stop.
//   MIRROR      two pieces whose names are each other's sides are not each other's reflection across x.
//   MISALIGNED  a child's joint face at rest does not meet its parent's.
Fault :: enum u8 {
  UNSHOWN,
  FLOATING,
  BLOCKED,
  MIRROR,
  MISALIGNED,
}

// Problem is a fault at `piece`: for BLOCKED, axis `axis` at `value`, where nodes `nodes` first meet, and `clear`, the
// last value before that which is free (the stop to give the axis to be clear); for FLOATING,
// node `nodes[0]`, its group `value` away from the nearest node outside it; for MIRROR, the piece that sorts first of the
// pair, its rest `value` off its partner's reflection.
Problem :: struct {
  fault: Fault,
  piece: string,
  axis:  Axis,
  value: f32,
  nodes: [2]i32,
  clear: f32,
}

// TOUCH is how near two nodes count as touching, and a node as on a pivot.
@(private)
TOUCH :: 1e-3
@(private)
SWEEP_STEPS :: 24

// Shapes are the nodes' unit meshes, as points in their own unit space, and the boxes around them.
@(private)
Shapes :: struct {
  hulls:  [][][3]f32,
  bounds: []geometry.Aabb,
}

@(private)
node_shapes :: proc(rig: Rig) -> Shapes {
  out := Shapes{make([][][3]f32, len(rig.nodes), context.temp_allocator), make([]geometry.Aabb, len(rig.nodes), context.temp_allocator)}
  for n, i in rig.nodes {
    mesh := mechjoint.unit_mesh(n.unit, n.param)
    out.hulls[i] = make([][3]f32, len(mesh.vertices), context.temp_allocator)
    out.bounds[i] = geometry.AABB_UNDEFINED
    for v, k in mesh.vertices {
      out.hulls[i][k] = v.position
      out.bounds[i].min, out.bounds[i].max = linalg.min(out.bounds[i].min, v.position), linalg.max(out.bounds[i].max, v.position)
    }
    geometry.mesh_destroy(mesh)
  }
  return out
}

@(private)
node_box :: proc(m: Mat, bounds: geometry.Aabb) -> geometry.Obb {
  axes: matrix[3, 3]f32
  scale: [3]f32
  for c in 0 ..< 3 {
    column := [3]f32{m[0, c], m[1, c], m[2, c]}
    scale[c] = linalg.length(column)
    for r in 0 ..< 3 do axes[r, c] = column[r] / scale[c]
  }
  // a mirrored node reflects; its box is symmetric, so turning one axis around keeps the box and makes it a rotation
  if linalg.determinant(axes) < 0 do for r in 0 ..< 3 do axes[r, 0] = -axes[r, 0]
  return {mat_point(m, (bounds.min + bounds.max) / 2), (bounds.max - bounds.min) / 2 * scale, linalg.quaternion_from_matrix3(axes)}
}

// Posed is a rig's pieces, nodes and node boxes at some values.
@(private)
Posed :: struct {
  world, placed: []Mat,
  boxes:         []geometry.Obb,
}

@(private)
posed :: proc(rig: Rig, shapes: Shapes, values: []f32) -> Posed {
  drove := make([]f32, len(values), context.temp_allocator)
  copy(drove, values)
  rig_drive(rig, drove)
  out := Posed{make([]Mat, len(rig.pieces), context.temp_allocator), make([]Mat, len(rig.nodes), context.temp_allocator), make([]geometry.Obb, len(rig.nodes), context.temp_allocator)}
  pieces_world(rig, drove, IDENTITY, out.world)
  nodes_world(rig, out.world, out.placed)
  for m, i in out.placed do out.boxes[i] = node_box(m, shapes.bounds[i])
  return out
}

@(private)
hull :: proc(shapes: Shapes, at: Posed, i: int) -> [][3]f32 {
  out := make([][3]f32, len(shapes.hulls[i]), context.temp_allocator)
  for p, k in shapes.hulls[i] do out[k] = mat_point(at.placed[i], p)
  return out
}

// gap is how far apart nodes i and j are, 0 where they meet; boxes far apart settle it without their meshes.
@(private)
gap :: proc(shapes: Shapes, at: Posed, i, j: int) -> f32 {
  apart := -geometry.obb_overlap(at.boxes[i], at.boxes[j])
  if apart > TOUCH do return apart
  return geometry.convex_distance(hull(shapes, at, i), hull(shapes, at, j))
}

@(private)
on_point :: proc(shapes: Shapes, at: Posed, i: int, p: [3]f32) -> bool {
  return geometry.convex_distance(hull(shapes, at, i), {p}) <= TOUCH
}

@(private)
under :: proc(rig: Rig, piece, top: int) -> bool {
  for p := piece; p >= 0; p = int(rig.pieces[p].parent) do if p == top do return true
  return false
}

// rig_check finds where `rig` fails its mechanics (Fault): a free piece with nothing on its pivot, nodes joined to
// nothing, a stop that cannot be reached without its piece's nodes running into its holder's, sides that are not
// reflections, and joints whose faces do not meet. Nodes that touch at rest (a pin in its bores, a tang in
// its jaw, plates stacked flush) are joined by design and may go on touching.
rig_check :: proc(rig: Rig, allocator := context.allocator) -> []Problem {
  out := make([dynamic]Problem, allocator)
  shapes := node_shapes(rig)
  parts := rig_parts(rig)
  joints := rig_joints(rig, parts)
  segment := parts.head
  base := rig_values(rig, context.temp_allocator)
  rest := posed(rig, shapes, base)
  carried := make([]bool, len(rig.pieces), context.temp_allocator)
  steered := rig_steered(rig)
  for n in rig.nodes do for p := int(n.piece); p >= 0; p = int(rig.pieces[p].parent) do carried[p] = true
  for p, i in rig.pieces {
    if p.free == {} || p.parent < 0 || p.detached || steered[i] || !carried[i] || joints[i].centred != {false, false} do continue
    holder := segment[p.parent]
    pivot := mat_position(rest.world[i])
    shown := false
    for n, k in rig.nodes do shown ||= (segment[n.piece] == i || segment[n.piece] == holder) && on_point(shapes, rest, k, pivot)
    if !shown do append(&out, Problem{fault = .UNSHOWN, piece = p.name, nodes = {-1, -1}})
  }
  append(&out, ..floating(rig, shapes, rest)[:])
  mirror_faults(rig, &out)
  joint_faults(rig, joints, &out)
  step: virtual.Arena
  _ = virtual.arena_init_growing(&step)
  defer virtual.arena_destroy(&step)
  for p, i in rig.pieces do for axis in p.free {
    if p.lo[axis] >= p.hi[axis] || p.parent < 0 || !carried[i] do continue
    slot := slot_of(i, axis)
    holder := segment[p.parent]
    pairs := make([dynamic][2]int, context.temp_allocator)
    for m, a in rig.nodes do if under(rig, int(m.piece), i) {
      for h, b in rig.nodes do if segment[h.piece] == holder && gap(shapes, rest, a, b) > TOUCH do append(&pairs, [2]int{a, b})
    }
    for stop in ([2]f32{p.lo[axis], p.hi[axis]}) {
      values := make([]f32, len(base), context.temp_allocator)
      copy(values, base)
      sweep: for k in 1 ..= SWEEP_STEPS {
        context.temp_allocator = virtual.arena_allocator(&step)
        defer free_all(context.temp_allocator)
        values[slot] = base[slot] + (stop - base[slot]) * f32(k) / SWEEP_STEPS
        at := posed(rig, shapes, values)
        for pair in pairs do if gap(shapes, at, pair.x, pair.y) == 0 {
          append(&out, Problem{fault = .BLOCKED, piece = p.name, axis = axis, value = values[slot], nodes = {i32(pair.x), i32(pair.y)}, clear = base[slot] + (stop - base[slot]) * f32(k - 1) / SWEEP_STEPS})
          break sweep
        }
      }
    }
  }
  return out[:]
}

// joint_faults finds the joints a rig never refuses: a hinge or turntable turned off its parent's face (MISALIGNED).
@(private)
joint_faults :: proc(rig: Rig, joints: []Joint, out: ^[dynamic]Problem) {
  for c, i in rig.pieces do if joined(c) {
    j := joints[i]
    if j.centred == {false, false} && misaligned(c, j) do append(out, Problem{fault = .MISALIGNED, piece = c.name, nodes = {-1, -1}})
  }
}

// floating are the groups of nodes joined (touching at rest) to each other but not to the biggest group, the body: one
// problem per group, at its first node, its gap to the nearest node outside it.
@(private)
floating :: proc(rig: Rig, shapes: Shapes, rest: Posed) -> [dynamic]Problem {
  out := make([dynamic]Problem, context.temp_allocator)
  n := len(rig.nodes)
  gaps := make([]f32, n * n, context.temp_allocator)
  group := make([]int, n, context.temp_allocator)
  for &g, i in group do g = i
  find :: proc(group: []int, i: int) -> int {
    r := i
    for group[r] != r do r = group[r]
    return r
  }
  for a in 0 ..< n do for b in a + 1 ..< n {
    gaps[a * n + b] = gap(shapes, rest, a, b)
    gaps[b * n + a] = gaps[a * n + b]
    if gaps[a * n + b] <= TOUCH do group[find(group, a)] = find(group, b)
  }
  for &g, i in group do g = find(group, i)
  sizes := make([]int, n, context.temp_allocator)
  body := 0
  for g in group {
    sizes[g] += 1
    if sizes[g] > sizes[body] do body = g
  }
  nearest := make([]f32, n, context.temp_allocator)
  first := make([]int, n, context.temp_allocator)
  for &g in nearest do g = max(f32)
  for &f in first do f = -1
  for g, i in group do if g != body {
    if first[g] < 0 do first[g] = i
    for h, j in group do if h != g do nearest[g] = min(nearest[g], gaps[i * n + j])
  }
  for f, g in first do if f >= 0 do append(&out, Problem{fault = .FLOATING, piece = rig.pieces[rig.nodes[f].piece].name, value = nearest[g], nodes = {i32(f), -1}})
  return out
}
