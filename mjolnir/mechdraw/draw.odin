package mechdraw

import "../geometry"
import "../render"
import "core:log"
import "core:math"
import "core:math/linalg"
import "../mech"
import "../mechjoint"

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
  unit:  mechjoint.Unit,
  param: f32,
}

// Material is what a node of a mech is made of: its `color`, and `glow`, how much it lights up on its own (0 not at all,
// 1 its colour as bright as it is).
Material :: struct {
  color: [3]f32,
  glow:  f32,
}

// Look is how one node is drawn: its unit mesh (drawer_rig), the `hash` of its primitive that picks its colour from a
// palette, and its `material` where its piece has a named one.
Look :: struct {
  unit:     i32,
  hash:     u32,
  material: Maybe(Material),
}

// Shade is how nodes are lit, Blinn-Phong: toward `light`, world space; the `ambient` share of a colour every face gets, the
// `specular` brightness of the highlight and its `shininess`.
Shade :: struct {
  light:     [3]f32,
  ambient:   f32,
  specular:  f32,
  shininess: f32,
}

SHADE :: Shade {
  light     = {0.3, 0.8, 0.5},
  ambient   = 0.3,
  specular  = 0.35,
  shininess = 40,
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
  shade: [4]f32,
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

// drawer_rig is, per node of `rig`, how it is drawn: its unit mesh (made if the drawer has not made it yet) and, where
// its material is named in `materials`, that material.
drawer_rig :: proc(self: ^Drawer, r: ^render.Renderer, rig: mech.Rig, materials: map[string]Material = nil, allocator := context.allocator) -> []Look {
  out := make([]Look, len(rig.nodes), allocator)
  for n, i in rig.nodes {
    key := Made{n.unit, n.param}
    if key not_in self.made do self.made[key] = i32(drawer_unit(self, r, mechjoint.unit_mesh(n.unit, n.param)))
    material, named := materials[n.material]
    out[i] = {self.made[key], primitive_hash(n, self.made[key]), material if named else nil}
  }
  return out
}

// drawer_add adds a mech's nodes this tick: placed by `placed` (nodes_world, assemble), drawn as `looks` say
// (drawer_rig). A node with no material is the entry of `palette` its primitive hashes to (its unit and size, so equal
// primitives share a colour; `seed` reshuffles).
drawer_add :: proc(self: ^Drawer, placed: []mech.Mat, looks: []Look, palette: [][3]f32, seed: u32 = 0) {
  for l, i in looks {
    m := placed[i]
    material := l.material.? or_else Material{palette[mix(l.hash, i32(seed)) % u32(len(palette))], 0}
    append(&self.added, Added{l.unit, {{{m[0, 0], m[0, 1], m[0, 2], m[0, 3]}, {m[1, 0], m[1, 1], m[1, 2], m[1, 3]}, {m[2, 0], m[2, 1], m[2, 2], m[2, 3]}}, {material.color.r, material.color.g, material.color.b, material.glow}}})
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
    shade = {shade.ambient, shade.specular, shade.shininess, 0},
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

@(private)
mix :: proc(h: u32, v: i32) -> u32 {
  return (h ~ u32(v)) * 16777619
}

// primitive_hash is the FNV-1a hash of node n's primitive: its drawer unit and its size on its piece, to 1/10000.
@(private)
primitive_hash :: proc(n: mech.Node, unit: i32) -> u32 {
  h := mix(2166136261, unit)
  for c in 0 ..< 3 do h = mix(h, i32(math.round(linalg.length(n.local[c].xyz) * 10000)))
  return h
}
