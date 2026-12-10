package ribbon

import "../containers"
import "../render"
import "core:math"
import "core:math/linalg"
import "core:slice"

// POINTS is the most points a ribbon has (ribbon.slang RIBBON_POINTS).
POINTS :: 16
// SUBSTEP is the simulation's fixed step, in seconds: ribbons move the same at any frame rate.
SUBSTEP :: f32(1.0 / 120.0)
// ITERATIONS is how many times a substep pulls the segments back toward their rest length.
ITERATIONS :: 4

// Ribbon is how a kind of ribbon moves and looks (make_ribbon fills the defaults; ribbon_create
// stores one). `points` (2 ..= POINTS) spread over `length` units at rest. Each substep a point
// keeps its momentum less `drag` per second, falls by `weight` (units/s², down -Y) and is pushed
// about by `turbulence` (units/s²); then each segment stretched past its rest length is pulled
// `stiffness` (0..1) of the way back to it, slack being free, and the pinned head never moves.
// Released, a ribbon lives `fade` more seconds, fading out. Width (units) and colour go from the
// head (start) to the tail (end). It is drawn in `style`, `glow` times as bright (over 1 blooms),
// its pattern running `scroll` lengths a second toward the tail and eaten by `noise` (0 smooth ..
// 1 torn into wisps); `shader`, one of yours from shader_create, replaces the style.
Ribbon :: struct {
  points:      int,
  length:      f32,
  stiffness:   f32,
  drag:        f32,
  weight:      f32,
  turbulence:  f32,
  fade:        f32,
  width_start: f32,
  width_end:   f32,
  color_start: [4]f32,
  color_end:   [4]f32,
  style:       Style,
  glow:        f32,
  scroll:      f32,
  noise:       f32,
  shader:      render.ShaderHandle,
}

// Style is a built-in look of a ribbon (ribbon_<style>.slang).
Style :: enum u8 {
  // its colour, brightest along the middle
  PLAIN,
  // a hot white core fading to its colour, licking away from the head
  FIRE,
  // a bright core jumping about inside a faint glow
  ELECTRIC,
  // a crisp pale band with glints
  FROST,
  // soft billowing wisps, thinning out
  SMOKE,
}

// RibbonHandle is a stored Ribbon (ribbon_create).
RibbonHandle :: distinct u32

// StrandHandle is one live ribbon (spawn); stale once it faded out.
StrandHandle :: distinct containers.Handle

// What a draw reads of one ribbon (ribbon.slang Strand): its points (xyz, w its speed in
// units/s), its colours, and its widths, opacity and point count.
@(private)
GpuStrand :: struct {
  points:      [POINTS][4]f32,
  color_start: [4]f32,
  color_end:   [4]f32,
  shape:       [4]f32,
  // glow, scroll, noise, seed
  look:        [4]f32,
}

// System holds every ribbon: the kinds, and the live ones in arrays by slot index.
System :: struct {
  ribbons:  [dynamic]Ribbon,
  slots:    containers.Slots,
  kind:     []RibbonHandle, // its Ribbon
  points:   [][POINTS][3]f32,
  last:     [][POINTS][3]f32, // where each point was a substep ago (Verlet)
  head:     [][3]f32, // where its point 0 is pinned
  released: []f32, // seconds since it was released; < 0 while pinned
  time:     f32, // simulated seconds (turbulence)
  pending:  f32, // seconds not yet simulated: less than a substep
  buffer:   render.BufferHandle, // every drawn ribbon's GpuStrand
  styles:   [Style]render.ShaderHandle, // the built-in looks
}

@(private = "file")
STYLE_SHADERS := [Style][]u8 {
  .PLAIN    = #load("ribbon_plain." + render.SHADER_EXT),
  .FIRE     = #load("ribbon_fire." + render.SHADER_EXT),
  .ELECTRIC = #load("ribbon_electric." + render.SHADER_EXT),
  .FROST    = #load("ribbon_frost." + render.SHADER_EXT),
  .SMOKE    = #load("ribbon_smoke." + render.SHADER_EXT),
}

// the blending of each built-in look: light adds up, smoke covers
@(private = "file")
STYLE_BLEND := [Style]render.BlendMode {
  .PLAIN    = .ADDITIVE,
  .FIRE     = .ADDITIVE,
  .ELECTRIC = .ADDITIVE,
  .FROST    = .ADDITIVE,
  .SMOKE    = .ALPHA,
}

// init makes room for `capacity` live ribbons and, given a renderer, their GPU buffer and the
// built-in looks' shaders (without one, ribbons simulate but stage_draw draws nothing).
init :: proc(self: ^System, capacity: int, r: ^render.Renderer = nil) -> bool {
  containers.slots_init(&self.slots, u32(capacity) + 1)
  n := capacity + 1
  self.kind = make([]RibbonHandle, n)
  self.points = make([][POINTS][3]f32, n)
  self.last = make([][POINTS][3]f32, n)
  self.head = make([][3]f32, n)
  self.released = make([]f32, n)
  if r == nil do return true
  self.buffer = render.buffer_create(r, make([]GpuStrand, capacity, context.temp_allocator)) or_return
  for source, style in STYLE_SHADERS do self.styles[style] = shader_create(self, r, source, STYLE_BLEND[style]) or_return
  return true
}

// shutdown frees the ribbons and their GPU buffer and shader (destroy your own shaders first).
shutdown :: proc(self: ^System, r: ^render.Renderer = nil) {
  if r != nil {
    for s in self.styles do render.shader_destroy(r, s)
    render.buffer_destroy(r, self.buffer)
  }
  containers.slots_destroy(&self.slots)
  delete(self.ribbons)
  delete(self.kind)
  delete(self.points)
  delete(self.last)
  delete(self.head)
  delete(self.released)
  self^ = {}
}

// shader_create makes a ribbon draw shader from a compiled shader written against ribbon.slang
// (its fs_main; #load("name." + render.SHADER_EXT)), blended by `blend`, depth-tested, writing
// no depth.
shader_create :: proc(self: ^System, r: ^render.Renderer, source: []u8, blend: render.BlendMode = .ADDITIVE) -> (render.ShaderHandle, bool) #optional_ok {
  state := render.DrawState{topology = .TRIANGLE_LIST, cull = .NONE, blend = blend, depth_test = true}
  return render.draw_shader_create(r, source, state, self.buffer)
}

// make_ribbon returns a Ribbon for ribbon_create.
make_ribbon :: proc(
  points := POINTS,
  length: f32 = 1,
  stiffness: f32 = 1,
  drag: f32 = 2,
  weight: f32 = 0,
  turbulence: f32 = 0,
  fade: f32 = 0.5,
  width_start: f32 = 0.2,
  width_end: f32 = 0,
  color_start: [4]f32 = {1, 1, 1, 1},
  color_end: [4]f32 = {1, 1, 1, 0},
  style: Style = .PLAIN,
  glow: f32 = 1,
  scroll: f32 = 0,
  noise: f32 = 0,
  shader: render.ShaderHandle = 0,
) -> Ribbon {
  return {
    points = points,
    length = length,
    stiffness = stiffness,
    drag = drag,
    weight = weight,
    turbulence = turbulence,
    fade = fade,
    width_start = width_start,
    width_end = width_end,
    color_start = color_start,
    color_end = color_end,
    style = style,
    glow = glow,
    scroll = scroll,
    noise = noise,
    shader = shader,
  }
}

// ribbon_create stores `kind`; its ribbons follow edits made through `ribbon`.
ribbon_create :: proc(self: ^System, kind: Ribbon) -> RibbonHandle {
  append(&self.ribbons, kind)
  return RibbonHandle(len(self.ribbons) - 1)
}

// ribbon returns the stored Ribbon of `h` to edit in place.
ribbon :: proc(self: ^System, h: RibbonHandle) -> ^Ribbon {
  return &self.ribbons[h]
}

// spawn starts a ribbon of `kind` pinned at `head`, every point there: it grows out as the head
// moves. False when there is no room.
spawn :: proc(self: ^System, kind: RibbonHandle, head: [3]f32) -> (s: StrandHandle, ok: bool) #optional_ok {
  i := containers.slots_alloc(&self.slots) or_return
  self.kind[i] = kind
  self.head[i] = head
  self.released[i] = -1
  for &p in self.points[i] do p = head
  self.last[i] = self.points[i]
  return StrandHandle(containers.slots_handle(&self.slots, i)), true
}

// pin moves the head of ribbon `s` to `head`; a released or faded one ignores it.
pin :: proc(self: ^System, s: StrandHandle, head: [3]f32) {
  if !containers.slots_valid(&self.slots, s) do return
  self.head[s.index] = head
}

// release lets go of ribbon `s`'s head: the whole ribbon falls free and fades out over its fade.
release :: proc(self: ^System, s: StrandHandle) {
  if !containers.slots_valid(&self.slots, s) || self.released[s.index] >= 0 do return
  self.released[s.index] = 0
}

// alive reports whether ribbon `s` is still there (pinned, or released and not yet faded out).
alive :: proc(self: ^System, s: StrandHandle) -> bool {
  return containers.slots_valid(&self.slots, s)
}

// clear drops every live ribbon at once (a new map); the kinds stay.
clear :: proc(self: ^System) {
  cursor: u32
  for i in containers.slots_next(&self.slots, &cursor) do containers.slots_free(&self.slots, i)
}

// step simulates every ribbon `dt` seconds on, in whole substeps (the rest waits for the next
// call), freeing those that faded out.
step :: proc(self: ^System, dt: f32) {
  self.pending += max(dt, 0)
  for self.pending >= SUBSTEP {
    self.pending -= SUBSTEP
    self.time += SUBSTEP
    cursor: u32
    for i in containers.slots_next(&self.slots, &cursor) {
      substep(self, i)
      if self.released[i] >= 0 do self.released[i] += SUBSTEP
      if self.released[i] > self.ribbons[self.kind[i]].fade do containers.slots_free(&self.slots, i)
    }
  }
}

// One substep of ribbon i: Verlet motion of the free points, then the stretched segments pulled
// back toward their rest length, each end moving by its share (a pinned head takes none).
@(private)
substep :: proc(self: ^System, i: u32) {
  k := self.ribbons[self.kind[i]]
  n := clamp(k.points, 2, POINTS)
  p := &self.points[i]
  last := &self.last[i]
  // a point's share of a correction: the pinned head takes none
  free: [POINTS]f32
  for &f in free do f = 1
  free[0] = f32(int(self.released[i] >= 0))
  keep := max(1 - k.drag * SUBSTEP, 0)
  h2 := SUBSTEP * SUBSTEP
  for j in 0 ..< n {
    push := k.turbulence * flutter(self.time, f32(i), f32(j)) - {0, k.weight, 0}
    moved := p[j] + (p[j] - last[j]) * keep + push * h2
    last[j] = p[j]
    p[j] = linalg.lerp(p[j], moved, free[j])
  }
  p[0] = linalg.lerp(self.head[i], p[0], free[0])
  rest := k.length / f32(n - 1)
  for _ in 0 ..< ITERATIONS {
    for j in 1 ..< n {
      d := p[j] - p[j - 1]
      l := linalg.length(d)
      share := free[j - 1] + free[j]
      fix := d * (k.stiffness * max(l - rest, 0) / max(l, 1e-6) / share)
      p[j - 1] += fix * free[j - 1]
      p[j] -= fix * free[j]
    }
  }
}

// A smooth pseudo-random push of unit size for point j of ribbon i at time t.
@(private)
flutter :: proc(t, i, j: f32) -> [3]f32 {
  return {
    math.sin(t * 7.3 + j * 1.7 + i * 3.1),
    math.sin(t * 5.9 + j * 2.3 + i * 1.3) * 0.5,
    math.sin(t * 6.7 + j * 1.1 + i * 2.7),
  }
}

// stage_draw draws every ribbon this tick (render.stage_draw): grouped by shader, one draw each.
stage_draw :: proc(self: ^System, r: ^render.Renderer) {
  if self.buffer == 0 do return
  Drawn :: struct {
    shader: render.ShaderHandle,
    index:  u32,
  }
  live := make([dynamic]Drawn, context.temp_allocator)
  cursor: u32
  for i in containers.slots_next(&self.slots, &cursor) {
    k := self.ribbons[self.kind[i]]
    append(&live, Drawn{k.shader if k.shader != 0 else self.styles[k.style], i})
  }
  // each shader's ribbons one contiguous run
  slice.sort_by_key(live[:], proc(d: Drawn) -> render.ShaderHandle {return d.shader})
  gpu := make([]GpuStrand, len(live), context.temp_allocator)
  for d, n in live do gpu[n] = strand_gpu(self, d.index)
  render.buffer_write(r, self.buffer, gpu)
  for first := 0; first < len(live); {
    last := first
    for last < len(live) && live[last].shader == live[first].shader do last += 1
    render.stage_draw(r, live[first].shader, render.VertexCount((POINTS - 1) * 6), u32(last - first), DrawParams{u32(first)})
    first = last
  }
}

// What a ribbon draw pushes (ribbon.slang Params): its first strand in the buffer.
@(private)
DrawParams :: struct {
  first: u32,
}

// The GPU view of ribbon i.
@(private)
strand_gpu :: proc(self: ^System, i: u32) -> (g: GpuStrand) {
  k := self.ribbons[self.kind[i]]
  for p, j in self.points[i] {
    speed := linalg.length(p - self.last[i][j]) / SUBSTEP
    g.points[j] = {p.x, p.y, p.z, speed}
  }
  opacity := 1 - clamp(self.released[i] / max(k.fade, 1e-6), 0, 1)
  g.color_start, g.color_end = k.color_start, k.color_end
  g.shape = {k.width_start, k.width_end, opacity, f32(clamp(k.points, 2, POINTS))}
  g.look = {k.glow, k.scroll, k.noise, f32(i) * 0.618}
  return
}
