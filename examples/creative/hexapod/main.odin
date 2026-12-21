// Hexapod: a six-legged spider mech loaded from its rig, walking and running by keyed cycles mixed at one phase (mech.mix),
// turning by an additive layer, carried by root motion (mech.clip_travel). Four and eight legs are the same parts and clips
// on other rigs, so the choice only swaps the rig. Its look control turns the head to the camera (mech.rig_override), its feet stand on the ground (mech.feet_plant).
// Drawn by mechdraw.Drawer.
package main

import "core:fmt"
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
LEGS := [3]string{"4", "6", "8"}
LEGS_CHOSEN := [3]string{"[4]", "[6]", "[8]"}
TURN_LIMIT :: 0.5
CONTACT :: 0.4

PALETTE := [?][3]f32{{0.2, 0.22, 0.27}, {0.45, 0.5, 0.56}, {0.72, 0.46, 0.2}, {0.78, 0.22, 0.12}, {0.16, 0.6, 0.66}}

Clips :: enum {
  WALK,
  RUN,
  TURN,
}

Model :: struct {
  rig:      mech.Rig,
  looks:    []mechdraw.Look,
  feet:     [dynamic]mech.Foot,
  clips:    [Clips]int,
  ahead:    int,
  yaw:      int,
  pitch:    int,
}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  models:   [3]Model,
  chosen:   int,
  speed:    f32,
  turn:     f32,
  heading:  f32,
  position: [3]f32,
  phase:    f32,
  looking:  bool,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.turn = 0.1
  app.chosen = 1
  app.looking = true
  if !platform.init(&app.platform, 1280, 720, "Hexapod") do return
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

model_init :: proc(app: ^App, m: ^Model, file: []u8) -> bool {
  rig, error, loaded := mech.rig_load(file)
  if !loaded {
    log.error(error)
    return false
  }
  m.rig = rig
  materials: map[string]mechdraw.Material
  defer delete(materials)
  materials["shell"] = {color = {0.78, 0.22, 0.12}}
  materials["amber"] = {color = {0.95, 0.6, 0.15}}
  materials["bronze"] = {color = {0.72, 0.46, 0.2}}
  materials["steel"] = {color = {0.5, 0.55, 0.62}}
  materials["plate"] = {color = {0.16, 0.18, 0.23}}
  materials["bone"] = {color = {0.92, 0.88, 0.75}}
  materials["lens"] = {color = {0.16, 0.75, 0.8}, glow = 0.9}
  m.looks = mechdraw.drawer_rig(&app.drawer, &app.renderer, rig, materials)
  for clip, i in rig.clips {
    switch clip.name {
    case "walk":
      m.clips[.WALK] = i
    case "run":
      m.clips[.RUN] = i
    case "turn":
      m.clips[.TURN] = i
    }
  }
  for side in ([]string{"l", "r"}) do for leg in 1 ..= 4 {
    hip, tip := fmt.tprintf("%s_coxa%d.swing", side, leg), fmt.tprintf("%s_tarsus%d.ankle", side, leg)
    foot, found := mech.foot_make(rig, hip, tip)
    if found do append(&m.feet, foot)
  }
  m.ahead, _ = mech.piece_slot(rig, "hop", .MOVE_Z)
  m.yaw, _ = mech.piece_slot(rig, "look", .ROTATE_Y)
  m.pitch, _ = mech.piece_slot(rig, "look", .ROTATE_X)
  return true
}

model_destroy :: proc(m: ^Model) {
  for &foot in m.feet do mech.foot_destroy(&foot)
  delete(m.feet)
  delete(m.looks)
  mech.rig_destroy(&m.rig)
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
  files := [3][]u8{#load("assets/quadrupod.mech"), #load("assets/hexapod.mech"), #load("assets/octopod.mech")}
  for &m, i in app.models do if !model_init(app, &m, files[i]) do return .FAIL
  app.orbit = {yaw = 0.7, pitch = 0.35, distance = 8, target = app.position}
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
  app.orbit.target = app.position
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  m := &app.models[app.chosen]
  values := make([]f32, len(m.rig.pieces) * mech.AXES, context.temp_allocator)
  walk(app, m, dt, values)
  look(app, m, values)
  place(app, m, values)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

length :: proc(m: ^Model, which: Clips) -> f32 {
  return mech.clip_length(m.rig.clips[m.clips[which]])
}

play :: proc(m: ^Model, which: Clips, seconds, weight: f32, loop := true, additive := false) -> mech.Play {
  k := m.clips[which]
  return {k, seconds, weight, loop, additive}
}

travelled :: proc(m: ^Model, which: Clips, from, to: f32) -> f32 {
  k := m.clips[which]
  return mech.clip_travel(m.rig.clips[k], m.ahead, from, to, true)
}

// walk steps the cycles on at one phase, carries the spider as far as their root motion goes, turning it by the additive
// layer, and poses `values` from them.
walk :: proc(app: ^App, m: ^Model, dt: f32, values: []f32) {
  from := app.phase
  app.phase += dt / math.lerp(length(m, .WALK), length(m, .RUN), app.speed)
  distance := math.lerp(
    travelled(m, .WALK, from * length(m, .WALK), app.phase * length(m, .WALK)),
    travelled(m, .RUN, from * length(m, .RUN), app.phase * length(m, .RUN)),
    app.speed,
  )
  app.heading += app.turn * distance
  app.position.xz += distance * [2]f32{math.sin(app.heading), math.cos(app.heading)}
  plays := [?]mech.Play {
    play(m, .WALK, app.phase * length(m, .WALK), 1 - app.speed),
    play(m, .RUN, app.phase * length(m, .RUN), app.speed),
    play(m, .TURN, length(m, .TURN), app.turn / TURN_LIMIT, loop = false, additive = true),
  }
  mech.mix(m.rig, plays[:], values)
  mech.rig_override(values, m.ahead, mech.rig_values(m.rig, context.temp_allocator)[m.ahead], 1)
}

look :: proc(app: ^App, m: ^Model, values: []f32) {
  eye := render.main_camera(&app.renderer).position
  to := eye - app.position
  bearing := math.atan2(to.x, to.z) - app.heading
  bearing = math.atan2(math.sin(bearing), math.cos(bearing))
  rise := math.atan2(to.y, math.hypot(to.x, to.z))
  weight: f32 = 1 if app.looking else 0
  mech.rig_override(values, m.yaw, clamp(bearing, -1, 1), weight)
  mech.rig_override(values, m.pitch, clamp(rise, -0.5, 0.5), weight)
}

place :: proc(app: ^App, m: ^Model, values: []f32) {
  mech.rig_drive(m.rig, values)
  root := linalg.matrix4_from_trs_f32(app.position, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
  mech.feet_plant(m.rig, m.feet[:], values, root, CONTACT)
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
  if debugui.window(&app.debug, "Hexapod", {20, 20, 280, 160}) {
    mu.layout_row(ctx, {90, 50, 50, 50}, 0)
    mu.label(ctx, "legs")
    for i in 0 ..< len(app.models) {
      if .SUBMIT in mu.button(ctx, LEGS_CHOSEN[i] if i == app.chosen else LEGS[i]) do app.chosen = i
    }
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Look at me", &app.looking)
    mu.layout_row(ctx, {90, -1}, 0)
    mu.label(ctx, "walk/run")
    mu.slider(ctx, &app.speed, 0, 1, 0, "%.2f")
    mu.label(ctx, "turn")
    mu.slider(ctx, &app.turn, -TURN_LIMIT, TURN_LIMIT, 0, "%.2f")
  }
}
