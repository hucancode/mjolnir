// Phoenix: a mech phoenix loaded from its rig, beating and gliding by keyed cycles mixed at one phase (mech.mix),
// diving through a one-shot it fades into, banking by an additive layer, carried by root motion (mech.clip_travel).
// Its spread control piece fans the feathers through drivers and its look control piece turns the head to the camera
// (mech.rig_override); mech.assemble builds it from flying parts. Drawn by mechdraw.Drawer.
package main

import "core:log"
import "core:math"
import "core:math/linalg"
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
CRUISE :: 4
FADE :: 0.3
BUILD_SECONDS :: 8

PALETTE := [?][3]f32{{0.32, 0.1, 0.1}, {0.5, 0.14, 0.1}, {0.22, 0.12, 0.16}, {0.62, 0.3, 0.12}}

Clips :: enum {
  FLAP,
  GLIDE,
  DIVE,
  BANK,
}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  rig:      mech.Rig,
  looks:    []mechdraw.Look,
  clips:    [Clips]int,
  ahead:    int,
  yaw:      int,
  pitch:    int,
  spread:   int,
  glide:    f32,
  turn:     f32,
  fan:      f32,
  heading:  f32,
  position: [3]f32,
  phase:    f32,
  clock:    f32,
  diving:   bool,
  fanning:  bool,
  looking:  bool,
  build:    struct {
    t:       f32,
    playing: bool,
    begun:   [dynamic]mech.Mat,
  },
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.turn = 0.12
  app.position = {-1 / app.turn, CRUISE, 0}
  app.fan = 1
  app.looking = true
  app.build.playing = true
  if !platform.init(&app.platform, 1280, 720, "Phoenix") do return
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

setup :: proc(app: ^App) -> mjolnir.Setup {
  r := &app.renderer
  if !render.ready(r) do return .WAIT
  sun := render.light_create(r, render.make_directional_light())
  mjolnir.spawn(&app.scene, r, sun, rotation = linalg.quaternion_from_forward_and_up([3]f32{-0.4, -1, -0.3}, [3]f32{0, 1, 0}))
  if !debugui.init(&app.debug, r) do return .FAIL
  if !mechdraw.drawer_init(&app.drawer, r, MAX_NODES) do return .FAIL
  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {60, 0.05, 60})
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 10, radius = 40)), {0, 14, 0})
  rig, error, loaded := mech.rig_load(#load("assets/phoenix.mech"))
  if !loaded {
    log.error(error)
    return .FAIL
  }
  app.rig = rig
  materials: map[string]mechdraw.Material
  defer delete(materials)
  materials["gold"] = {color = {1, 0.8, 0.22}, glow = 0.5}
  materials["amber"] = {color = {1, 0.55, 0.1}, glow = 0.5}
  materials["flame"] = {color = {0.96, 0.28, 0.07}, glow = 0.6}
  materials["crimson"] = {color = {0.75, 0.07, 0.12}, glow = 0.45}
  materials["violet"] = {color = {0.55, 0.12, 0.45}, glow = 0.4}
  materials["azure"] = {color = {0.2, 0.75, 0.95}, glow = 0.9}
  materials["talon"] = {color = {1, 0.92, 0.65}, glow = 0.7}
  materials["talon_dark"] = {color = {0.22, 0.1, 0.08}, glow = 0}
  app.looks = mechdraw.drawer_rig(&app.drawer, r, rig, materials)
  for clip, i in rig.clips {
    switch clip.name {
    case "flap":
      app.clips[.FLAP] = i
    case "glide":
      app.clips[.GLIDE] = i
    case "dive":
      app.clips[.DIVE] = i
    case "bank":
      app.clips[.BANK] = i
    }
  }
  app.ahead, _ = mech.piece_slot(rig, "flight.travel", .MOVE_Z)
  app.yaw, _ = mech.piece_slot(rig, "look", .ROTATE_Y)
  app.pitch, _ = mech.piece_slot(rig, "look", .ROTATE_X)
  app.spread, _ = mech.piece_slot(rig, "spread", .ROTATE_X)
  app.orbit = {yaw = 0.7, pitch = 0.2, distance = 9, target = app.position}
  return .READY
}

shutdown :: proc(app: ^App) {
  delete(app.build.begun)
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  delete(app.looks)
  mech.rig_destroy(&app.rig)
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
  if app.build.playing do app.build.t = min(1, app.build.t + dt / BUILD_SECONDS)
  app.build.playing &= app.build.t < 1
  app.orbit.target = app.position
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  values := make([]f32, len(app.rig.pieces) * mech.AXES, context.temp_allocator)
  fly(app, dt, values)
  look(app, values)
  place(app, values)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

length :: proc(app: ^App, which: Clips) -> f32 {
  return mech.clip_length(app.rig.clips[app.clips[which]])
}

play :: proc(app: ^App, which: Clips, seconds, weight: f32, loop := true, additive := false) -> mech.Play {
  k := app.clips[which]
  return {k, seconds, weight, loop, additive}
}

travelled :: proc(app: ^App, which: Clips, from, to: f32, loop := true) -> f32 {
  k := app.clips[which]
  return mech.clip_travel(app.rig.clips[k], app.ahead, from, to, loop)
}

// fly steps the cycles on at one phase, carries the phoenix as far as their root motion goes (and the dive's), banking into
// its turn, and poses `values` from them all: the cycles fading out into the dive and back.
fly :: proc(app: ^App, dt: f32, values: []f32) {
  before := app.clock
  if app.diving do app.clock += dt
  dive := length(app, .DIVE)
  app.diving &= app.clock < dive
  fade := min(app.clock / FADE, (dive - app.clock) / FADE, 1) if app.diving else 0
  from := app.phase
  app.phase += dt / math.lerp(length(app, .FLAP), length(app, .GLIDE), app.glide)
  cycle := math.lerp(
    travelled(app, .FLAP, from * length(app, .FLAP), app.phase * length(app, .FLAP)),
    travelled(app, .GLIDE, from * length(app, .GLIDE), app.phase * length(app, .GLIDE)),
    app.glide,
  )
  distance := cycle * (1 - fade)
  if app.diving do distance += travelled(app, .DIVE, before, app.clock, loop = false)
  app.heading += app.turn * distance
  app.position.xz += distance * [2]f32{math.sin(app.heading), math.cos(app.heading)}
  plays := [?]mech.Play {
    play(app, .FLAP, app.phase * length(app, .FLAP), (1 - app.glide) * (1 - fade)),
    play(app, .GLIDE, app.phase * length(app, .GLIDE), app.glide * (1 - fade)),
    play(app, .DIVE, app.clock, fade, loop = false),
    play(app, .BANK, length(app, .BANK), app.turn / 0.3, loop = false, additive = true),
  }
  mech.mix(app.rig, plays[:], values)
  mech.rig_override(values, app.ahead, mech.rig_values(app.rig, context.temp_allocator)[app.ahead], 1)
  mech.rig_override(values, app.spread, app.fan, 1 if app.fanning else 0)
}

look :: proc(app: ^App, values: []f32) {
  eye := render.main_camera(&app.renderer).position
  to := eye - app.position
  bearing := math.atan2(to.x, to.z) - app.heading
  bearing = math.atan2(math.sin(bearing), math.cos(bearing))
  rise := math.atan2(to.y, math.hypot(to.x, to.z))
  weight: f32 = 1 if app.looking else 0
  mech.rig_override(values, app.yaw, clamp(bearing, -1, 1), weight)
  mech.rig_override(values, app.pitch, clamp(rise, -0.5, 0.5), weight)
}

// place puts every node on its piece, or flying to it while the phoenix assembles.
place :: proc(app: ^App, values: []f32) {
  rig := app.rig
  mech.rig_drive(rig, values)
  root := linalg.matrix4_from_trs_f32(app.position, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
  bones := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  live := make([]mech.Mat, len(rig.nodes), context.temp_allocator)
  mech.pieces_world(rig, values, root, bones)
  mech.nodes_world(rig, bones, live)
  placed := live
  if app.build.t == 0 || len(app.build.begun) != len(bones) {
    resize(&app.build.begun, len(bones))
    copy(app.build.begun[:], bones)
  }
  if app.build.t < 1 {
    placed = make([]mech.Mat, len(rig.nodes), context.temp_allocator)
    mech.assemble(rig, bones, live, app.build.begun[:], app.build.t, mech.ASSEMBLY, placed)
  }
  mechdraw.drawer_add(&app.drawer, placed, app.looks, PALETTE[:])
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  if debugui.window(&app.debug, "Phoenix", {20, 20, 280, 250}) {
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Look at me", &app.looking)
    mu.checkbox(ctx, "Spread by hand", &app.fanning)
    if .SUBMIT in mu.button(ctx, "Dive") do app.diving, app.clock = true, 0
    if .SUBMIT in mu.button(ctx, "Assemble") do app.build.t, app.build.playing = 0, true
    mu.layout_row(ctx, {90, -1}, 0)
    mu.label(ctx, "flap/glide")
    mu.slider(ctx, &app.glide, 0, 1, 0, "%.2f")
    mu.label(ctx, "turn")
    mu.slider(ctx, &app.turn, -0.3, 0.3, 0, "%.2f")
    mu.label(ctx, "spread")
    mu.slider(ctx, &app.fan, 0, 1.2, 0, "%.2f")
    mu.label(ctx, "assembled")
    if .CHANGE in mu.slider(ctx, &app.build.t, 0, 1, 0, "%.2f") do app.build.playing = false
  }
}
