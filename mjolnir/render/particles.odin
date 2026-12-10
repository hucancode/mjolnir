package render

import "../containers"
import "core:log"
// Emitters spawn into the particle ring of Config.particles, mesh emitters into their range of
// Config.mesh_particles (flush_particles).

// Emitter spawns particles from every slot it is attached to: emission_rate per second (0
// pauses it), each living particle_lifetime seconds and blending from the *_start values to the
// *_end ones. make_emitter fills the defaults; emitter_create stores one.
//
// Without a mesh its particles are textured points: size_* is a particle's side in pixels seen
// from 1 unit away, shrinking with distance; they live in the ring of Config.particles.
//
// With a mesh its particles are scene nodes drawing mesh with material, any material type
// yours included: size_* is their scale, spin their turn in radians per second about an axis of
// their own, the colors tint them (mesh_vertex.slang multiplies Node.tint into the vertex
// color), and a .SPRITE material shows frame age * frame_rate of frame_count. Each frame an
// update shader moves them and writes their nodes: `update` (particle_shader_create) or the
// built-in one. They take the `capacity` slots from first_slot, which nothing else may use, and
// `capacity` of Config.mesh_particles; mesh, material, first_slot, capacity and no_shadow are read
// at emitter_create.
Emitter :: struct #align(16) {
  initial_velocity:  [3]f32,
  velocity_spread:   f32,
  color_start:       [4]f32,
  color_end:         [4]f32,
  position_spread:   f32,
  size_start:        f32,
  size_end:          f32,
  particle_lifetime: f32,
  weight:            f32,
  weight_spread:     f32,
  // particles per second
  emission_rate:     f32,
  // the particles' texture, NO_TEXTURE for none
  texture:           TextureHandle,
  // per second, the fraction of speed a particle sheds: 0 flies free, 4 stops within about a second
  drag:              f32,
  // how its particles meet what is behind them: blended by their alpha, or added (glows, sparks)
  blend:             ParticleBlend,
  spin:              f32,
  frame_rate:        f32,
  mesh:              MeshHandle,
  material:          MaterialHandle,
  first_slot:        u32,
  capacity:          u32,
  frame_count:       u32,
  update:            ParticleShaderHandle,
  no_shadow:         b32,
  _pad:              u32,
}

// ParticleBlend is how particles are drawn over the image: blended by their alpha (smoke, dust)
// or their colour added (fire, sparks, magic), which blooms past 1.
ParticleBlend :: enum u32 {
  ALPHA,
  ADDITIVE,
}
#assert(size_of(Emitter) == 128)

// ParticleShaderHandle is an update shader of mesh particles (particle_shader_create); 0 is the
// built-in one.
ParticleShaderHandle :: distinct u32

// EmitterHandle identifies an emitter (emitter_create).
EmitterHandle :: distinct u32

// A one-shot emission (emit): count particles at slot, queued until the next flush, which gives
// it placement row `row` for that frame only.
@(private)
Burst :: struct {
  emitter: EmitterHandle,
  slot:    u32,
  count:   u32,
  row:     u32,
}

// Where an emitter is attached, or a burst's row for one frame (`burst` particles, 0 for an
// attachment). The emit pass reads the frame's new particles in placement order: placement i
// takes [emit_first, the next placement's emit_first).
// Its particles go to particles[dest_base + (dest_cursor + k) % dest_capacity]: the ring, or a
// mesh emitter's range.
@(private)
EmitterPlacement :: struct {
  emitter:       EmitterHandle,
  node:          u32,
  emit_first:    u32,
  burst:         u32,
  dest_base:     u32,
  dest_capacity: u32,
  dest_cursor:   u32,
  _pad:          u32,
}

// ForceField pulls particles toward every slot it is attached to (push them with a negative
// strength) within area_of_effect (0 pauses it), and swirls them by tangent_strength.
ForceField :: struct {
  tangent_strength: f32,
  strength:         f32,
  area_of_effect:   f32,
}

// ForceFieldHandle identifies a force field (force_field_create).
ForceFieldHandle :: distinct u32

@(private)
ForceFieldPlacement :: struct {
  force_field: ForceFieldHandle,
  node:       u32,
}

// emitter_create stores `e`; attach places it at slots. It lives until emitter_destroy or
// teardown. A mesh emitter takes its capacity of Config.mesh_particles and draws from its slots
// (Emitter); false when there is no room.
emitter_create :: proc(self: ^Renderer, e: Emitter) -> (handle: EmitterHandle, ok: bool) #optional_ok {
  lock(self)
  count := e.capacity if e.mesh != 0 else 0
  base := containers.ranges_alloc(&self.mesh_particle_ranges, count) or_return
  i, created := resource_create(self, .EMITTERS, e)
  if !created {
    containers.ranges_free(&self.mesh_particle_ranges, base)
    return
  }
  if int(i) >= len(self.mesh_emitters) do resize(&self.mesh_emitters, int(i) + 1)
  self.mesh_emitters[i] = {base = base, count = count}
  for slot in e.first_slot ..< e.first_slot + count do attach(self, SlotHandle(slot), MeshAttachment{mesh = e.mesh, material = e.material, no_shadow = bool(e.no_shadow)})
  return EmitterHandle(i), true
}

// particle_shader_create makes an update shader for mesh emitters (Emitter.update) from a
// compiled shader written against shader/particle_update.slang: #load("name." + SHADER_EXT).
particle_shader_create :: proc(self: ^Renderer, source: []u8) -> (handle: ParticleShaderHandle, ok: bool) #optional_ok {
  lock(self)
  pipeline := dev.compute_pipeline_create(&self.gpu, {source, pipeline_layout(self, .PARTICLE_UPDATE)}) or_return
  for p, i in self.particle_shaders do if i > 0 && p == 0 {
    self.particle_shaders[i] = pipeline
    return ParticleShaderHandle(i), true
  }
  append(&self.particle_shaders, pipeline)
  return ParticleShaderHandle(len(self.particle_shaders) - 1), true
}

// particle_shader_destroy frees an update shader; emitters naming it run the built-in one.
particle_shader_destroy :: proc(self: ^Renderer, handle: ParticleShaderHandle) {
  lock(self)
  if handle == 0 || int(handle) >= len(self.particle_shaders) do return
  dev.pipeline_retire(&self.gpu, self.particle_shaders[handle])
  self.particle_shaders[handle] = 0
}

// The particles of mesh emitter i: its range of Config.mesh_particles (past the ring), its
// size, 0 for an emitter without a mesh, and where its next particle goes.
@(private)
MeshEmitter :: struct {
  base, count, cursor: u32,
}

// emitter returns the emitter of `handle`, to edit in place; every slot it is attached to
// follows. The pointer is valid for this tick: getting it marks the data for upload, so get
// it again next tick.
emitter :: proc(self: ^Renderer, handle: EmitterHandle) -> (^Emitter, bool) #optional_ok {
  return resource(self, .EMITTERS, Emitter, u32(handle))
}

// emit spawns count particles of emitter once, from slot's transform, on the next frame,
// whatever its emission_rate (an emitter whose rate is 0 only bursts). A slot removed before
// then emits nothing.
emit :: proc(self: ^Renderer, slot: $H, emitter: EmitterHandle, count: u32) {
  if count == 0 do return
  lock(self)
  append(&self.bursts, Burst{emitter = emitter, slot = slot_index(slot), count = count})
}

// emitter_destroy frees the emitter; slots it stays attached to emit nothing, and a mesh
// emitter's slots are emptied.
emitter_destroy :: proc(self: ^Renderer, handle: EmitterHandle) {
  lock(self)
  e, live := emitter(self, handle)
  if !live do return
  m := self.mesh_emitters[handle]
  for slot in e.first_slot ..< e.first_slot + m.count do release(self, SlotHandle(slot))
  containers.ranges_free(&self.mesh_particle_ranges, m.base)
  self.mesh_emitters[handle] = {}
  resource_destroy(self, .EMITTERS, u32(handle))
}

// force_field_create stores `f`; attach places it at slots. It lives until force_field_destroy or teardown.
force_field_create :: proc(self: ^Renderer, f: ForceField) -> (handle: ForceFieldHandle, ok: bool) #optional_ok {
  i := resource_create(self, .FORCE_FIELDS, f) or_return
  return ForceFieldHandle(i), true
}

// force_field returns the force field of `handle`, to edit in place; the pointer is valid for
// this tick: getting it marks the data for upload, so get it again next tick.
force_field :: proc(self: ^Renderer, handle: ForceFieldHandle) -> (^ForceField, bool) #optional_ok {
  return resource(self, .FORCE_FIELDS, ForceField, u32(handle))
}

// force_field_destroy frees the force field; slots it stays attached to pull nothing.
force_field_destroy :: proc(self: ^Renderer, handle: ForceFieldHandle) {
  resource_destroy(self, .FORCE_FIELDS, u32(handle))
}

// make_emitter returns an Emitter for emitter_create.
make_emitter :: proc(
  texture: TextureHandle = 0,
  emission_rate: f32 = 50.0,
  initial_velocity: [3]f32 = {0, 1, 0},
  velocity_spread: f32 = 0.5,
  color_start: [4]f32 = {1, 1, 1, 1},
  color_end: [4]f32 = {1, 1, 1, 0},
  particle_lifetime: f32 = 2.0,
  position_spread: f32 = 0.0,
  size_start: f32 = 100.0,
  size_end: f32 = 100.0,
  weight: f32 = 1.0,
  weight_spread: f32 = 0.0,
  drag: f32 = 0.0,
  blend: ParticleBlend = .ALPHA,
  mesh: MeshHandle = 0,
  material: MaterialHandle = 0,
  first_slot: u32 = 0,
  capacity: u32 = 0,
  spin: f32 = 0.0,
  frame_rate: f32 = 0.0,
  frame_count: u32 = 1,
  update: ParticleShaderHandle = 0,
  no_shadow := false,
) -> Emitter {
  return {
    emission_rate     = emission_rate,
    initial_velocity  = initial_velocity,
    velocity_spread   = velocity_spread,
    color_start       = color_start,
    color_end         = color_end,
    particle_lifetime = particle_lifetime,
    position_spread   = position_spread,
    size_start        = size_start,
    size_end          = size_end,
    weight            = weight,
    weight_spread     = weight_spread,
    texture           = texture,
    drag              = drag,
    blend             = blend,
    mesh              = mesh,
    material          = material,
    first_slot        = first_slot,
    capacity          = capacity,
    spin              = spin,
    frame_rate        = frame_rate,
    frame_count       = frame_count,
    update            = update,
    no_shadow         = b32(no_shadow),
  }
}

// make_force_field returns a ForceField for force_field_create.
make_force_field :: proc(
  area_of_effect: f32 = 5.0,
  strength: f32 = 1.0,
  tangent_strength: f32 = 0.0,
) -> ForceField {
  return {
    tangent_strength = tangent_strength,
    strength         = strength,
    area_of_effect   = area_of_effect,
  }
}

// Frees the rows of the bursts the last frame emitted and gives the queued ones a row each.
@(private)
place_bursts :: proc(self: ^Renderer) {
  kept := 0
  for b in self.bursts {
    if b.row != 0 {
      containers.slots_free(&self.slots[.EMITTER_PLACEMENTS], b.row)
      clear_entry(self, .EMITTER_PLACEMENTS, b.row)
      continue
    }
    row, ok := pool_alloc(self, .EMITTER_PLACEMENTS)
    if !ok {
      log.warnf("No room for another placed emitter; the burst is dropped")
      continue
    }
    write_table(self, .EMITTER_PLACEMENTS, EmitterPlacement)[row] = {emitter = b.emitter, node = b.slot, burst = b.count}
    mark_dirty(self, .EMITTER_PLACEMENTS, int(row))
    self.bursts[kept] = b
    self.bursts[kept].row = row
    kept += 1
  }
  resize(&self.bursts, kept)
}

// Emitter placements take consecutive ranges of the frame's new particles, which take
// consecutive ring slots after the previous frame's. A placement emits what
// floor(rate * particle_time) grew by, so it carries no fraction from frame to frame.
@(private)
flush_particles :: proc(self: ^Renderer) {
  place_bursts(self)
  emitters := write_table(self, .EMITTERS, Emitter)
  placements := write_table(self, .EMITTER_PLACEMENTS, EmitterPlacement)[:self.slots[.EMITTER_PLACEMENTS].high_water]
  p := &self.particle_params
  p.emit_cursor = (p.emit_cursor + p.emit_total) % p.capacity
  t0, t1 := self.particle_time, self.time
  p.delta_time = f32(t1 - t0)
  total: u32
  for &pl, i in placements {
    // a free row reads emitter 0, whose rate is 0
    rate := f64(max(emitters[pl.emitter].emission_rate, 0))
    emit := pl.burst if pl.burst != 0 else u32(u64(rate * t1) - u64(rate * t0))
    dest := [3]u32{0, p.capacity, p.emit_cursor + total}
    if m := &self.mesh_emitters[pl.emitter]; m.count > 0 {
      // a particle of the range takes at most one new particle per frame
      emit = min(emit, m.count)
      dest = {self.config.particles + m.base, m.count, m.cursor}
      m.cursor = (m.cursor + emit) % m.count
    }
    if pl.emit_first != total || dest != {pl.dest_base, pl.dest_capacity, pl.dest_cursor} {
      pl.emit_first = total
      pl.dest_base, pl.dest_capacity, pl.dest_cursor = dest[0], dest[1], dest[2]
      mark_dirty(self, .EMITTER_PLACEMENTS, i)
    }
    total += emit
  }
  // a ring slot takes at most one new particle per frame
  p.emit_total = min(total, p.capacity)
  p.emitter_placement_count = u32(len(placements))
  p.force_field_placement_count = self.slots[.FORCE_FIELD_PLACEMENTS].high_water
  p.frame_counter += 1
}
