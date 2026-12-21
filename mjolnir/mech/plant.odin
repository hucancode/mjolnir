package mech

import "core:math"
import "core:math/linalg"

REACH_ITERATIONS :: 10
REACH_DAMPING :: 0.01
REACH_STEP :: 0.35
REACH_PROBE :: 1e-3

// Foot is a leg that stands on the ground: `chain` its pieces from the hip down to the foot's piece, whose origin is what the
// leg reaches with, `dofs` the slots of the turns it reaches by, `nodes` the foot's look. `anchor` is where the foot is held, once `placed`.
Foot :: struct {
  chain:  []int,
  dofs:   []int,
  nodes:  []int,
  anchor: [3]f32,
  placed: bool,
}

// foot_make is the foot of the leg hanging from piece `hip` down to piece `tip`: the turns of the pieces between that no driver
// sets are what plant reaches by.
foot_make :: proc(rig: Rig, hip, tip: string, allocator := context.allocator) -> (foot: Foot, ok: bool) {
  context.allocator = allocator
  top := piece_find(rig, hip) or_return
  chain := make([dynamic]int, context.temp_allocator)
  for i := piece_find(rig, tip) or_return; i != top; i = int(rig.pieces[i].parent) {
    if i < 0 do return {}, false
    inject_at(&chain, 0, i)
  }
  inject_at(&chain, 0, top)
  driven := make([]bool, len(rig.pieces) * AXES, context.temp_allocator)
  for op in rig.ops do if op.code == .STORE do driven[op.index] = true
  dofs := make([dynamic]int, context.temp_allocator)
  for i in chain do for a in ([]Axis{.ROTATE_X, .ROTATE_Y, .ROTATE_Z}) do if a in rig.pieces[i].free && !driven[slot_of(i, a)] do append(&dofs, slot_of(i, a))
  inside := make([]bool, len(rig.pieces), context.temp_allocator)
  for p, i in rig.pieces do inside[i] = i == chain[len(chain) - 1] || (p.parent >= 0 && inside[p.parent])
  nodes := make([dynamic]int, context.temp_allocator)
  for n, i in rig.nodes do if inside[n.piece] do append(&nodes, i)
  foot.chain = make([]int, len(chain))
  foot.dofs = make([]int, len(dofs))
  foot.nodes = make([]int, len(nodes))
  copy(foot.chain, chain[:])
  copy(foot.dofs, dofs[:])
  copy(foot.nodes, nodes[:])
  return foot, true
}

foot_destroy :: proc(foot: ^Foot) {
  delete(foot.chain)
  delete(foot.dofs)
  delete(foot.nodes)
  foot^ = {}
}

// feet_plant stands `feet` on the ground (y = 0) in pose `values` (driven, placed under `root`): a foot whose lowest point is
// within `contact` of the ground and has not moved on by `contact` from where it landed is reached down onto it and held
// there, the leg reaching back for it as the body moves on, then let go as it lifts or moves off. Run it after rig_drive; it
// leaves `values` driven.
feet_plant :: proc(rig: Rig, feet: []Foot, values: []f32, root: Mat, contact: f32) {
  world := make([]Mat, len(rig.pieces), context.temp_allocator)
  firms := make([]f32, len(feet), context.temp_allocator)
  pieces_world(rig, values, root, world)
  for &foot, i in feet {
    origin := mat_position(world[foot.chain[len(foot.chain) - 1]])
    low := foot_height(rig, foot, world)
    if !foot.placed do foot.anchor, foot.placed = origin, true
    down := smooth(2 * (1 - low / contact))
    still := smooth(1 - linalg.length((origin - foot.anchor).xz) / contact)
    firms[i] = down * still
    foot.anchor = math.lerp(foot.anchor, origin, 1 - firms[i])
    held := [3]f32{foot.anchor.x, origin.y - low, foot.anchor.z}
    reach(rig, foot, values, hip_of(rig, foot, world, root), math.lerp(origin, held, firms[i]))
  }
  pieces_world(rig, values, root, world)
  for foot, i in feet {
    origin := mat_position(world[foot.chain[len(foot.chain) - 1]])
    reach(rig, foot, values, hip_of(rig, foot, world, root), origin - {0, foot_height(rig, foot, world) * firms[i], 0})
  }
}

@(private)
smooth :: proc(t: f32) -> f32 {
  t := clamp(t, 0, 1)
  return t * t * (3 - 2 * t)
}

@(private)
hip_of :: proc(rig: Rig, foot: Foot, world: []Mat, root: Mat) -> Mat {
  parent := rig.pieces[foot.chain[0]].parent
  return world[parent] if parent >= 0 else root
}

// foot_height is how high the lowest corner of the foot's nodes is.
@(private)
foot_height :: proc(rig: Rig, foot: Foot, world: []Mat) -> f32 {
  low := f32(math.F32_MAX)
  for i in foot.nodes {
    n := rig.nodes[i]
    m := world[n.piece] * n.local
    for corner in 0 ..< 8 {
      c := [3]f32{f32(corner & 1) - 0.5, f32(corner >> 1 & 1) - 0.5, f32(corner >> 2 & 1) - 0.5}
      low = min(low, mat_point(m, c).y)
    }
  }
  return low
}

// reach turns the leg of `foot` (hung from the placement `hip`) in `values` so that its end comes to `target` as near as its stops
// allow, by damped least squares on the turns that move it.
@(private)
reach :: proc(rig: Rig, foot: Foot, values: []f32, hip: Mat, target: [3]f32) {
  end :: proc(rig: Rig, foot: Foot, values: []f32, hip: Mat) -> [3]f32 {
    rig_drive(rig, values)
    m := hip
    for i in foot.chain do m = m * piece_local(rig.pieces[i], values[i * AXES:][:AXES])
    return mat_position(m)
  }
  n := len(foot.dofs)
  columns := make([][3]f32, n, context.temp_allocator)
  for _ in 0 ..< REACH_ITERATIONS {
    here := end(rig, foot, values, hip)
    error := target - here
    for slot, k in foot.dofs {
      values[slot] += REACH_PROBE
      columns[k] = (end(rig, foot, values, hip) - here) / REACH_PROBE
      values[slot] -= REACH_PROBE
    }
    gram := REACH_DAMPING * linalg.identity(matrix[3, 3]f32)
    for c in columns do gram += matrix[3, 3]f32{c.x * c.x, c.x * c.y, c.x * c.z, c.y * c.x, c.y * c.y, c.y * c.z, c.z * c.x, c.z * c.y, c.z * c.z}
    solved := linalg.inverse(gram) * error
    for slot, k in foot.dofs {
      piece, axis := slot / AXES, slot % AXES
      p := rig.pieces[piece]
      turned := values[slot] + clamp(linalg.dot(columns[k], solved), -REACH_STEP, REACH_STEP)
      values[slot] = clamp(turned, p.lo[axis], p.hi[axis]) if p.lo[axis] < p.hi[axis] else turned
    }
  }
  rig_drive(rig, values)
}
