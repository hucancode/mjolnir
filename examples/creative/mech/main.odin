// Mech: four bodies authored as nothing but pieces (assets/*.mech: a name, a holder, a place, a size, and which of its
// axes are free) and the walk and run keyed on them. The engine makes the joints and hardware when it loads them
// (mech.rig_load). It walks and runs by the two cycles mixed at one phase (mech.mix), carried by root motion
// (mech.clip_travel) and steered by turning as it goes. Sliders size each group of parts, which makes the rig again
// from the pieces. The panel counts what was authored against what was made. Drawn by mechdraw.Drawer.
package main

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import mu "vendor:microui"
import "mjolnir"
import "mjolnir/debugui"
import "mjolnir/input"
import "mjolnir/mech"
import "mjolnir/mechdraw"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

MAX_NODES :: 1024
NAMES := [4]string{"humanoid", "quadruped", "spider", "winged"}
NAMES_CHOSEN := [4]string{"[humanoid]", "[quadruped]", "[spider]", "[winged]"}
TURN_LIMIT :: 0.5

PALETTE := [?][3]f32{{0.2, 0.2, 0.23}, {0.32, 0.32, 0.36}, {0.2, 0.2, 0.23}, {0.78, 0.22, 0.12}}

Clips :: enum {
  WALK,
  RUN,
}

Group :: struct {
  label:    string,
  prefixes: []string,
  travel:   bool,
}

GROUPS := [4][]Group {
  {
    {"head", {"head"}, false},
    {"torso", {"torso"}, false},
    {"pelvis", {"root"}, false},
    {"arms", {"l_upper_arm", "r_upper_arm"}, false},
    {"legs", {"l_thigh", "r_thigh"}, true},
  },
  {{"head", {"neck", "head"}, false}, {"body", {"root"}, false}, {"front legs", {"l_scapula", "r_scapula"}, true}, {"hind legs", {"l_thigh", "r_thigh"}, false}, {"tail", {"tail"}, false}},
  {{"head", {"head"}, false}, {"body", {"root"}, false}, {"abdomen", {"abdomen"}, false}, {"legs", {"l_femur", "r_femur"}, true}},
  {{"head", {"neck", "head"}, false}, {"body", {"root"}, false}, {"wings", {"l_wing", "r_wing"}, false}, {"legs", {"l_thigh", "r_thigh"}, true}, {"tail", {"tail"}, false}},
}

PROPORTION_MIN :: 0.5
PROPORTION_MAX :: 2

Model :: struct {
  authored: mech.Rig,
  loaded:   virtual.Arena,
  made:     virtual.Arena,
  problems: int,
  rig:      mech.Rig,
  groups:   []Group,
  scales:   []f32,
  built:    []f32,
  travel:   f32,
  lift:     f32,
  heads:    f32,
  looks:    []mechdraw.Look,
  bindings: [][]i32,
  clips:    [Clips]int,
  ahead:    int,
  keys:     int,
}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  models:   [4]Model,
  chosen:   int,
  speed:    f32,
  turn:     f32,
  heading:  f32,
  position: [3]f32,
  phase:    f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.chosen = 1
  if !platform.init(&app.platform, 1280, 720, "Mech") do return
  if !render.init(&app.renderer, app.platform.window) do return
  if !world.init(&app.scene) do return
  mjolnir.run(
    mjolnir.Loop(App) {
      app = app,
      setup = setup,
      shutdown = shutdown,
      update = update,
      render = draw,
    },
  )
}

draw :: proc(app: ^App) -> bool {
  return mjolnir.frame(&app.platform, &app.renderer)
}

model_init :: proc(app: ^App, m: ^Model, groups: []Group, file: []u8) -> bool {
  if virtual.arena_init_growing(&m.loaded) != nil || virtual.arena_init_growing(&m.made) != nil do return false
  error: string
  ok: bool
  m.authored, error, ok = mech.rig_load(file, virtual.arena_allocator(&m.loaded))
  if !ok {
    log.error(error)
    return false
  }
  m.groups = groups
  m.scales = make([]f32, len(groups))
  for &v in m.scales do v = 1
  for clip in m.authored.clips do m.keys += len(clip.keys)
  m.problems = len(mech.rig_check(m.authored, context.temp_allocator))
  m.bindings = make([][]i32, len(m.authored.clips))
  for clip, i in m.authored.clips {
    m.bindings[i] = mech.clip_bind(m.authored, clip)
    switch clip.name {
    case "walk":
      m.clips[.WALK] = i
    case "run":
      m.clips[.RUN] = i
    }
  }
  m.ahead, _ = mech.piece_slot(m.authored, "root", .MOVE_Z)
  return true
}

model_destroy :: proc(m: ^Model) {
  for b in m.bindings do delete(b)
  delete(m.bindings)
  delete(m.looks)
  delete(m.scales)
  delete(m.built)
  virtual.arena_destroy(&m.made)
  virtual.arena_destroy(&m.loaded)
}

setup :: proc(app: ^App) -> mjolnir.Setup {
  r := &app.renderer
  if !render.ready(r) do return .WAIT
  sun := render.light_create(r, render.make_directional_light())
  mjolnir.spawn(&app.scene, r, sun, rotation = linalg.quaternion_from_forward_and_up([3]f32{-0.4, -1, -0.3}, [3]f32{0, 1, 0}))
  if !debugui.init(&app.debug, r) do return .FAIL
  if !mechdraw.drawer_init(&app.drawer, r, MAX_NODES) do return .FAIL
  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {60, 0.05, 60})
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 10, radius = 40)), {0, 14, 0})
  files := [4][]u8{#load("assets/humanoid.mech"), #load("assets/quadruped.mech"), #load("assets/spider.mech"), #load("assets/winged.mech")}
  for &m, i in app.models do if !model_init(app, &m, GROUPS[i], files[i]) do return .FAIL
  app.orbit = {yaw = 0.7, pitch = 0.35, distance = 6, target = app.position}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  for &m in app.models do model_destroy(&m)
  world.shutdown(&app.scene)
  debugui.shutdown(&app.debug)
  render.shutdown(&app.renderer)
  platform.shutdown(&app.platform)
  free(app)
}

update :: proc(app: ^App, dt: f32) {
  render.lock(&app.renderer)
  platform.read_input(&app.platform, &app.input)
  panel(app)
  app.orbit.target = app.position + {0, 0.8, 0}
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  m := &app.models[app.chosen]
  proportion(app, m)
  values := make([]f32, len(m.rig.pieces) * mech.AXES, context.temp_allocator)
  walk(app, m, dt, values)
  place(app, m, values)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

length :: proc(m: ^Model, which: Clips) -> f32 {
  return mech.clip_length(m.authored.clips[m.clips[which]])
}

play :: proc(m: ^Model, which: Clips, seconds, weight: f32) -> mech.Play {
  k := m.clips[which]
  return {k, m.bindings[k], seconds, weight, true, false}
}

travelled :: proc(m: ^Model, which: Clips, from, to: f32) -> f32 {
  k := m.clips[which]
  return mech.clip_travel(m.authored.clips[k], m.bindings[k], m.ahead, from, to, true)
}

group_of :: proc(groups: []Group, name: string) -> int {
  for g, i in groups do for prefix in g.prefixes do if strings.has_prefix(name, prefix) do return i
  return -1
}

// proportion sizes each group of pieces to its slider: a group's first piece is sized so that the group stands at that
// size whatever its holders are sized to, and everything it holds follows, so the rig is made again from the pieces
// when a slider has moved. The body is then stood on the ground and measured in heads (the first group's height).
proportion :: proc(app: ^App, m: ^Model) {
  if !slice.equal(m.scales, m.built) {
    sized := make([]f32, len(m.authored.pieces), context.temp_allocator)
    pieces := make([]mech.Piece, len(m.authored.pieces), context.temp_allocator)
    copy(pieces, m.authored.pieces[:])
    for &p, i in pieces {
      g := group_of(m.groups, p.name)
      held: f32 = 1
      held_group := -1
      if p.parent >= 0 {
        held = sized[p.parent]
        held_group = group_of(m.groups, pieces[p.parent].name)
      }
      sized[i] = m.scales[g] if g >= 0 && g != held_group else held
      p.rest_at *= held
      for a in 3 ..< 6 do p.pose[a], p.lo[a], p.hi[a] = p.pose[a] * sized[i], p.lo[a] * sized[i], p.hi[a] * sized[i]
      p.centre, p.size = p.centre * sized[i], p.size * sized[i]
      p.mate.base, p.mate.padding = p.mate.base * sized[i], p.mate.padding * sized[i]
    }
    free_all(virtual.arena_allocator(&m.made))
    m.rig, _, _ = mech.rig_make(pieces, m.authored.clips[:], m.authored.drivers[:], virtual.arena_allocator(&m.made))
    if len(m.looks) != len(m.rig.nodes) {
      delete(m.looks)
      m.looks = mechdraw.drawer_rig(&app.drawer, &app.renderer, m.rig)
    }
    delete(m.built)
    m.built = slice.clone(m.scales)
    for g, i in m.groups do if g.travel do m.travel = m.scales[i]
    measure(m)
  }
}

measure :: proc(m: ^Model) {
  rig := m.rig
  world := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  placed := make([]mech.Mat, len(rig.nodes), context.temp_allocator)
  mech.pieces_world(rig, mech.rig_values(rig, context.temp_allocator), mech.IDENTITY, world)
  mech.nodes_world(rig, world, placed)
  low, high := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
  for n, i in rig.nodes {
    for corner in 0 ..< 8 {
      p := mech.mat_point(placed[i], {f32(corner & 1) - 0.5, f32(corner >> 1 & 1) - 0.5, f32(corner >> 2 & 1) - 0.5})
      kind := 1 if group_of(m.groups, rig.pieces[n.piece].name) == 0 else 0
      low[kind], high[kind] = min(low[kind], p.y), max(high[kind], p.y)
    }
  }
  bottom := min(low[0], low[1])
  m.lift = -bottom
  m.heads = (max(high[0], high[1]) - bottom) / max(high[1] - low[1], 1e-3)
}

// walk steps the cycles on at one phase, carries the body as far as their root motion goes, turning it as it goes, and
// poses `values` from them.
walk :: proc(app: ^App, m: ^Model, dt: f32, values: []f32) {
  from := app.phase
  app.phase += dt / math.lerp(length(m, .WALK), length(m, .RUN), app.speed)
  distance := math.lerp(
    travelled(m, .WALK, from * length(m, .WALK), app.phase * length(m, .WALK)),
    travelled(m, .RUN, from * length(m, .RUN), app.phase * length(m, .RUN)),
    app.speed,
  )
  distance *= m.travel
  app.heading += app.turn * distance
  app.position.xz += distance * [2]f32{math.sin(app.heading), math.cos(app.heading)}
  plays := [?]mech.Play {
    play(m, .WALK, app.phase * length(m, .WALK), 1 - app.speed),
    play(m, .RUN, app.phase * length(m, .RUN), app.speed),
  }
  mech.mix(m.rig, plays[:], values)
  mech.rig_override(values, m.ahead, m.rig.pieces[m.ahead / mech.AXES].pose[mech.Axis.MOVE_Z], 1)
}

place :: proc(app: ^App, m: ^Model, values: []f32) {
  mech.rig_drive(m.rig, values)
  root := linalg.matrix4_from_trs_f32(app.position + {0, m.lift, 0}, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
  world := make([]mech.Mat, len(m.rig.pieces), context.temp_allocator)
  placed := make([]mech.Mat, len(m.rig.nodes), context.temp_allocator)
  mech.pieces_world(m.rig, values, root, world)
  mech.nodes_world(m.rig, world, placed)
  mechdraw.drawer_add(&app.drawer, placed, m.looks, PALETTE[:])
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  m := &app.models[app.chosen]
  if debugui.window(&app.debug, "Mech", {20, 20, 340, 440}) {
    mu.layout_row(ctx, {-1}, 0)
    for name, i in NAMES {
      if .SUBMIT in mu.button(ctx, NAMES_CHOSEN[i] if i == app.chosen else name) do app.chosen = i
    }
    mu.layout_row(ctx, {90, -1}, 0)
    mu.label(ctx, "walk/run")
    mu.slider(ctx, &app.speed, 0, 1, 0, "%.2f")
    mu.label(ctx, "turn")
    mu.slider(ctx, &app.turn, -TURN_LIMIT, TURN_LIMIT, 0, "%.2f")
    for g, i in m.groups {
      mu.label(ctx, g.label)
      mu.slider(ctx, &m.scales[i], PROPORTION_MIN, PROPORTION_MAX, 0, "%.2f")
    }
    mu.layout_row(ctx, {-1}, 0)
    mu.label(ctx, fmt.tprintf("problems: %d", m.problems))
    mu.label(ctx, fmt.tprintf("height: %.1f heads", m.heads))
    mu.label(ctx, fmt.tprintf("authored: %d pieces", len(m.authored.pieces)))
    mu.label(ctx, fmt.tprintf("made: %d nodes", len(m.rig.nodes)))
    mu.label(ctx, fmt.tprintf("motion: %d clips, %d keys", len(m.rig.clips), m.keys))
  }
}
