package main

import "core:math/linalg"
import "core:mem/virtual"
import "../../mjolnir/geometry"
import "../../mjolnir/mech"

// Fault is how a rig's look fails its mechanics:
//
//   UNSHOWN   nothing drawn sits on a moving bone's pivot.
//   FLOATING  a node touches nothing joined to the body.
//   BLOCKED   turning or sliding a channel toward its stop drives its bone's nodes into its holder's before the stop.
Fault :: enum u8 {
  UNSHOWN,
  FLOATING,
  BLOCKED,
}

// Problem is a fault at `bone`: for BLOCKED, channel `axis` at `value`, where nodes `nodes` first meet; for FLOATING,
// node `nodes[0]`, its group `value` away from the nearest node outside it.
Problem :: struct {
  fault: Fault,
  bone:  string,
  axis:  mech.Axis,
  value: f32,
  nodes: [2]i32,
}

// TOUCH is how near two nodes count as touching, and a node as on a pivot.
TOUCH :: 1e-3
SWEEP_STEPS :: 24

// Shapes are the nodes' unit meshes, as points in their own unit space, and the boxes around them.
Shapes :: struct {
  hulls:  [][][3]f32,
  bounds: []geometry.Aabb,
}

node_shapes :: proc(rig: mech.Rig) -> Shapes {
  out := Shapes{make([][][3]f32, len(rig.nodes), context.temp_allocator), make([]geometry.Aabb, len(rig.nodes), context.temp_allocator)}
  for n, i in rig.nodes {
    mesh := mech.unit_mesh(n.unit, n.param, false)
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

node_box :: proc(m: mech.Mat, bounds: geometry.Aabb) -> geometry.Obb {
  axes: matrix[3, 3]f32
  scale: [3]f32
  for c in 0 ..< 3 {
    column := [3]f32{m[0, c], m[1, c], m[2, c]}
    scale[c] = linalg.length(column)
    for r in 0 ..< 3 do axes[r, c] = column[r] / scale[c]
  }
  // a mirrored node reflects; its box is symmetric, so turning one axis around keeps the box and makes it a rotation
  if linalg.determinant(axes) < 0 do for r in 0 ..< 3 do axes[r, 0] = -axes[r, 0]
  return {mech.mat_point(m, (bounds.min + bounds.max) / 2), (bounds.max - bounds.min) / 2 * scale, linalg.quaternion_from_matrix3(axes)}
}

// Posed is a rig's bones, nodes and node boxes at some values.
Posed :: struct {
  world, placed: []mech.Mat,
  boxes:         []geometry.Obb,
}

posed :: proc(rig: mech.Rig, shapes: Shapes, values: []f32) -> Posed {
  drove := make([]f32, len(values), context.temp_allocator)
  copy(drove, values)
  mech.rig_drive(rig, drove)
  out := Posed{make([]mech.Mat, len(rig.bones), context.temp_allocator), make([]mech.Mat, len(rig.nodes), context.temp_allocator), make([]geometry.Obb, len(rig.nodes), context.temp_allocator)}
  mech.bones_world(rig, drove, mech.IDENTITY, out.world)
  mech.nodes_world(rig, out.world, out.placed)
  for m, i in out.placed do out.boxes[i] = node_box(m, shapes.bounds[i])
  return out
}

hull :: proc(shapes: Shapes, at: Posed, i: int) -> [][3]f32 {
  out := make([][3]f32, len(shapes.hulls[i]), context.temp_allocator)
  for p, k in shapes.hulls[i] do out[k] = mech.mat_point(at.placed[i], p)
  return out
}

// gap is how far apart nodes i and j are, 0 where they meet; boxes far apart settle it without their meshes.
gap :: proc(shapes: Shapes, at: Posed, i, j: int) -> f32 {
  apart := -geometry.obb_overlap(at.boxes[i], at.boxes[j])
  if apart > TOUCH do return apart
  return geometry.convex_distance(hull(shapes, at, i), hull(shapes, at, j))
}

on_point :: proc(shapes: Shapes, at: Posed, i: int, p: [3]f32) -> bool {
  return geometry.convex_distance(hull(shapes, at, i), {p}) <= TOUCH
}

// segments are, per bone, the bone that carries it rigidly: itself if it moves (has channels) or is the root, else its
// parent's segment.
segments :: proc(rig: mech.Rig) -> []int {
  moves := make([]bool, len(rig.bones), context.temp_allocator)
  for c in rig.channels do moves[c.bone] = true
  out := make([]int, len(rig.bones), context.temp_allocator)
  for b, i in rig.bones do out[i] = i if moves[i] || b.parent < 0 else out[b.parent]
  return out
}

under :: proc(rig: mech.Rig, bone, top: int) -> bool {
  for b := bone; b >= 0; b = int(rig.bones[b].parent) do if b == top do return true
  return false
}

// rig_check finds where the nodes of `rig` fail its channels: a moving bone with nothing on its pivot, nodes joined
// to nothing, and a stop that cannot be reached without its bone's nodes running into its holder's. Nodes that touch
// at rest (a pin in its bores, a tang in its jaw, plates stacked flush) are joined by design and may go on touching.
rig_check :: proc(rig: mech.Rig, allocator := context.allocator) -> []Problem {
  out := make([dynamic]Problem, allocator)
  shapes := node_shapes(rig)
  segment := segments(rig)
  base := mech.rig_values(rig, context.temp_allocator)
  rest := posed(rig, shapes, base)
  carried := make([]bool, len(rig.bones), context.temp_allocator)
  for n in rig.nodes do for b := int(n.bone); b >= 0; b = int(rig.bones[b].parent) do carried[b] = true
  for c, ci in rig.channels {
    b := int(c.bone)
    if ci > 0 && int(rig.channels[ci - 1].bone) == b || rig.bones[b].parent < 0 || !carried[b] do continue
    holder := segment[rig.bones[b].parent]
    pivot := mech.mat_position(rest.world[b])
    shown := false
    for n, i in rig.nodes do shown ||= (segment[n.bone] == b || segment[n.bone] == holder) && on_point(shapes, rest, i, pivot)
    if !shown do append(&out, Problem{fault = .UNSHOWN, bone = rig.bones[b].name, nodes = {-1, -1}})
  }
  append(&out, ..floating(rig, shapes, rest)[:])
  step: virtual.Arena
  _ = virtual.arena_init_growing(&step)
  defer virtual.arena_destroy(&step)
  for c, ci in rig.channels {
    b := int(c.bone)
    if c.lo >= c.hi || rig.bones[b].parent < 0 || !carried[b] do continue
    holder := segment[rig.bones[b].parent]
    pairs := make([dynamic][2]int, context.temp_allocator)
    for m, i in rig.nodes do if under(rig, int(m.bone), b) {
      for h, j in rig.nodes do if segment[h.bone] == holder && gap(shapes, rest, i, j) > TOUCH do append(&pairs, [2]int{i, j})
    }
    for stop in ([2]f32{c.lo, c.hi}) {
      values := make([]f32, len(base), context.temp_allocator)
      copy(values, base)
      sweep: for k in 1 ..= SWEEP_STEPS {
        context.temp_allocator = virtual.arena_allocator(&step)
        defer free_all(context.temp_allocator)
        values[ci] = base[ci] + (stop - base[ci]) * f32(k) / SWEEP_STEPS
        at := posed(rig, shapes, values)
        for p in pairs do if gap(shapes, at, p.x, p.y) == 0 {
          append(&out, Problem{.BLOCKED, rig.bones[b].name, c.axis, values[ci], {i32(p.x), i32(p.y)}})
          break sweep
        }
      }
    }
  }
  return out[:]
}

// floating are the groups of nodes joined (touching at rest) to each other but not to the biggest group, the body: one
// problem per group, at its first node, its gap to the nearest node outside it.
floating :: proc(rig: mech.Rig, shapes: Shapes, rest: Posed) -> [dynamic]Problem {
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
  for f, g in first do if f >= 0 do append(&out, Problem{.FLOATING, rig.bones[rig.nodes[f].bone].name, .ROTATE_X, nearest[g], {i32(f), -1}})
  return out
}
