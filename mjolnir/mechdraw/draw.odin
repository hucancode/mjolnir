package mechdraw

import "../geometry"
import "../render"
import "core:log"
import "core:math"
import "core:math/linalg"
import "../mech"

// Drawer draws the pieces of every mech at once: the pieces added this tick, sorted by unit mesh,
// one instanced draw per unit (mech.slang), into every camera and casting shadows.
Drawer :: struct {
  shader:   render.ShaderHandle,
  buffer:   render.BufferHandle,
  capacity: int,
  units:    [dynamic]render.MeshHandle,
  added:    [dynamic]Added,
}

// Shade is how pieces are lit: toward `light`, world space; the shade, base and light tones of their
// colour (by how a face looks toward the light); how bright a glowing piece lights.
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

// One piece as mech.slang reads it.
@(private)
GpuPiece :: struct {
  rows:  [3][4]f32,
  color: [4]f32,
}

@(private)
Added :: struct {
  unit:  i32,
  piece: GpuPiece,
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

// drawer_init makes a drawer of up to `capacity` pieces a tick.
drawer_init :: proc(self: ^Drawer, r: ^render.Renderer, capacity: int) -> bool {
  self.capacity = capacity
  self.buffer = render.buffer_create(r, make([]GpuPiece, capacity, context.temp_allocator)) or_return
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
  delete(self.added)
  self^ = {}
}

// drawer_unit makes `mesh` (consumed) a unit mesh: the id pieces name as their unit.
drawer_unit :: proc(self: ^Drawer, r: ^render.Renderer, mesh: geometry.Mesh) -> int {
  append(&self.units, render.mesh_create(r, mesh))
  return len(self.units) - 1
}

// drawer_hardware makes the unit meshes the joint hardware of mech.joint_add is built from.
drawer_hardware :: proc(self: ^Drawer, r: ^render.Renderer) -> mech.Hardware {
  return {
    box = drawer_unit(self, r, geometry.make_cube()),
    cylinder = drawer_unit(self, r, geometry.make_cylinder(segments = 24, height = 1)),
    sphere = drawer_unit(self, r, geometry.make_sphere()),
  }
}

// drawer_add adds a mech's pieces this tick: placed by `placed` (pieces_world, assemble). A piece's colour is
// the entry of `palette` its primitive hashes to (its unit and size, so equal primitives share a colour; `seed`
// reshuffles), a glowing piece's `glow_tint` as far as it glows. `units` maps the rig's unit ids to the drawer's
// (drawer_unit), for rigs numbering their units on their own; none: the same ids.
drawer_add :: proc(self: ^Drawer, rig: mech.Rig, placed: []mech.Mat, palette: [][4]f32, glow_tint := [4]f32{1, 1, 1, 1}, seed: u32 = 0, units: []i32 = nil) {
  for p, i in rig.pieces {
    m := placed[i]
    unit := units[p.unit] if units != nil else p.unit
    solid := palette[primitive_hash(p, unit, seed) % u32(len(palette))]
    c := solid + (glow_tint - solid) * min(p.glow, 1)
    append(&self.added, Added{unit, {{{m[0, 0], m[0, 1], m[0, 2], m[0, 3]}, {m[1, 0], m[1, 1], m[1, 2], m[1, 3]}, {m[2, 0], m[2, 1], m[2, 2], m[2, 3]}}, {c.r, c.g, c.b, p.glow}}})
  }
}

// drawer_stage draws what was added this tick (render.stage_draw) and empties it for the next.
drawer_stage :: proc(self: ^Drawer, r: ^render.Renderer, shade := SHADE) {
  defer clear(&self.added)
  n := len(self.added)
  if n > self.capacity {
    log.warnf("mech: %d pieces this tick, the drawer holds %d", n, self.capacity)
    n = self.capacity
  }
  starts := make([]int, len(self.units) + 1, context.temp_allocator)
  for a in self.added[:n] do starts[a.unit + 1] += 1
  for u in 0 ..< len(self.units) do starts[u + 1] += starts[u]
  sorted := make([]GpuPiece, n, context.temp_allocator)
  at := make([]int, len(self.units), context.temp_allocator)
  copy(at, starts[:len(self.units)])
  for a in self.added[:n] {
    sorted[at[a.unit]] = a.piece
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

// primitive_hash is the FNV-1a hash of piece p's primitive: its drawer unit and its size in the frame, to 1/10000.
@(private)
primitive_hash :: proc(p: mech.Piece, unit: i32, seed: u32) -> u32 {
  h := u32(2166136261) ~ (seed * 0x9e3779b1)
  mix :: proc(h: u32, v: i32) -> u32 {return (h ~ u32(v)) * 16777619}
  h = mix(h, unit)
  for c in 0 ..< 3 do h = mix(h, i32(math.round(linalg.length(p.local[c].xyz) * 10000)))
  return h
}
