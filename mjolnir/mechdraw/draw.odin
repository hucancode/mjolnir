package mechdraw

import "../geometry"
import "../render"
import "core:log"
import "core:math"
import "core:math/linalg"
import "../mech"

// Drawer draws the nodes of every mech at once: the nodes added this tick, sorted by unit mesh,
// one instanced draw per unit (mech.slang), into every camera and casting shadows.
Drawer :: struct {
  shader:   render.ShaderHandle,
  buffer:   render.BufferHandle,
  capacity: int,
  units:    [dynamic]render.MeshHandle,
  made:     map[Made]i32,
  added:    [dynamic]Added,
}

// Made is a mech unit mesh at a param, which the drawer makes once for every rig that uses it.
@(private)
Made :: struct {
  unit:  mech.Unit,
  param: f32,
}

// Shade is how nodes are lit, flat rather than PBR (solid-colour primitives gain nothing from material shading): toward `light`, world space; the shade, base and light tones of their
// colour (by how a face looks toward the light); how bright a glowing node lights.
Shade :: struct {
  light: [3]f32,
  tones: [3]f32,
  glow:  f32,
}

SHADE :: Shade {
  light = {0.3, 0.8, 0.5},
  tones = {0.45, 1, 1.5},
  glow  = 1,
}

// One node as mech.slang reads it.
@(private)
MechNode :: struct {
  rows:  [3][4]f32,
  color: [4]f32,
}

@(private)
Added :: struct {
  unit: i32,
  node: MechNode,
}

@(private)
DrawParams :: struct {
  first: u32,
  _:     [3]u32,
  light: [4]f32,
  tones: [4]f32,
}

@(private)
MECH_SHADER := #load("mech." + render.SHADER_EXT)

// drawer_init makes a drawer of up to `capacity` nodes a tick.
drawer_init :: proc(self: ^Drawer, r: ^render.Renderer, capacity: int) -> bool {
  self.capacity = capacity
  self.buffer = render.buffer_create(r, make([]MechNode, capacity, context.temp_allocator)) or_return
  state := render.DEFAULT_DRAW_STATE
  state.mesh_vertices = true
  state.shadow = true
  self.shader = render.draw_shader_create(r, MECH_SHADER, state, self.buffer) or_return
  return true
}

drawer_destroy :: proc(self: ^Drawer, r: ^render.Renderer) {
  render.shader_destroy(r, self.shader)
  render.buffer_destroy(r, self.buffer)
  delete(self.units)
  delete(self.made)
  delete(self.added)
  self^ = {}
}

// drawer_unit makes `mesh` (consumed) a unit mesh: the id a node is drawn with (drawer_add's `units`).
drawer_unit :: proc(self: ^Drawer, r: ^render.Renderer, mesh: geometry.Mesh) -> int {
  append(&self.units, render.mesh_create(r, mesh))
  return len(self.units) - 1
}

// drawer_rig is, per node of `rig`, the unit mesh it is drawn with, making the mech unit meshes not made yet.
drawer_rig :: proc(self: ^Drawer, r: ^render.Renderer, rig: mech.Rig, allocator := context.allocator) -> []i32 {
  out := make([]i32, len(rig.nodes), allocator)
  for n, i in rig.nodes {
    key := Made{n.unit, n.param}
    if key not_in self.made do self.made[key] = i32(drawer_unit(self, r, mech.unit_mesh(n.unit, n.param, false)))
    out[i] = self.made[key]
  }
  return out
}

// drawer_add adds a mech's nodes this tick: placed by `placed` (nodes_world, assemble), drawn with `units`
// (drawer_rig). A node's colour is the entry of `palette` its primitive hashes to (its unit and size, so equal
// primitives share a colour; `seed` reshuffles), a glowing node's `glow_tint` as far as it glows.
drawer_add :: proc(self: ^Drawer, rig: mech.Rig, placed: []mech.Mat, units: []i32, palette: [][4]f32, glow_tint := [4]f32{1, 1, 1, 1}, seed: u32 = 0) {
  for n, i in rig.nodes {
    m := placed[i]
    solid := palette[primitive_hash(n, units[i], seed) % u32(len(palette))]
    c := solid + (glow_tint - solid) * min(n.glow, 1)
    append(&self.added, Added{units[i], {{{m[0, 0], m[0, 1], m[0, 2], m[0, 3]}, {m[1, 0], m[1, 1], m[1, 2], m[1, 3]}, {m[2, 0], m[2, 1], m[2, 2], m[2, 3]}}, {c.r, c.g, c.b, n.glow}}})
  }
}

// drawer_stage draws what was added this tick (render.stage_draw) and empties it for the next.
drawer_stage :: proc(self: ^Drawer, r: ^render.Renderer, shade := SHADE) {
  defer clear(&self.added)
  n := len(self.added)
  if n > self.capacity {
    log.warnf("mech: %d nodes this tick, the drawer holds %d", n, self.capacity)
    n = self.capacity
  }
  starts := make([]int, len(self.units) + 1, context.temp_allocator)
  for a in self.added[:n] do starts[a.unit + 1] += 1
  for u in 0 ..< len(self.units) do starts[u + 1] += starts[u]
  sorted := make([]MechNode, n, context.temp_allocator)
  at := make([]int, len(self.units), context.temp_allocator)
  copy(at, starts[:len(self.units)])
  for a in self.added[:n] {
    sorted[at[a.unit]] = a.node
    at[a.unit] += 1
  }
  render.buffer_write(r, self.buffer, sorted)
  params := DrawParams {
    light = {shade.light.x, shade.light.y, shade.light.z, 0},
    tones = {shade.tones.x, shade.tones.y, shade.tones.z, shade.glow},
  }
  // an empty tick still stages, so nothing drawn before lingers
  if n == 0 && len(self.units) > 0 do render.stage_draw(r, self.shader, self.units[0], 0, params)
  for mesh, u in self.units {
    count := starts[u + 1] - starts[u]
    if count == 0 do continue
    params.first = u32(starts[u])
    render.stage_draw(r, self.shader, mesh, u32(count), params)
  }
}

// primitive_hash is the FNV-1a hash of node n's primitive: its drawer unit and its size on its bone, to 1/10000.
@(private)
primitive_hash :: proc(n: mech.Node, unit: i32, seed: u32) -> u32 {
  h := u32(2166136261) ~ (seed * 0x9e3779b1)
  mix :: proc(h: u32, v: i32) -> u32 {return (h ~ u32(v)) * 16777619}
  h = mix(h, unit)
  local := transmute(mech.Mat)n.local
  for c in 0 ..< 3 do h = mix(h, i32(math.round(linalg.length(local[c].xyz) * 10000)))
  return h
}
