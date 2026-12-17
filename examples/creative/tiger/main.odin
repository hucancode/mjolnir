// Tiger: a mech tiger loaded from its rig, walking and trotting by keyed cycles mixed at one phase (mech.mix),
// carried by their root motion (mech.clip_travel), its head turned to the camera by its look control bone
// (mech.rig_override), drawn by mechdraw.Drawer.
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

PALETTE := [?][4]f32{{0.93, 0.45, 0.1, 1}, {0.85, 0.38, 0.08, 1}, {0.97, 0.6, 0.2, 1}, {0.95, 0.9, 0.78, 1}, {0.2, 0.15, 0.12, 1}}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  rig:      mech.Rig,
  units:    []i32,
  bindings: [][]i32,
  walk:     int,
  trot:     int,
  pounce:   int,
  ahead:    int,
  yaw:      int,
  pitch:    int,
  pace:     f32,
  turn:     f32,
  heading:  f32,
  position: [3]f32,
  phase:    f32,
  clock:    f32,
  walking:  bool,
  pouncing: bool,
  looking:  bool,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.turn = 0.25
  app.position = {-1 / app.turn, 0, 0}
  app.walking = true
  app.looking = true
  if !platform.init(&app.platform, 1280, 720, "Tiger") do return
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
  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {40, 0.05, 40})
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 8, radius = 30)), {0, 8, 0})
  rig, error, loaded := mech.rig_load(#load("assets/tiger.mech"))
  if !loaded {
    log.error(error)
    return .FAIL
  }
  app.rig = rig
  app.units = mechdraw.drawer_rig(&app.drawer, r, rig)
  app.bindings = make([][]i32, len(rig.clips))
  for clip, i in rig.clips {
    app.bindings[i] = mech.clip_bind(rig, clip)
    switch clip.name {
    case "walk":
      app.walk = i
    case "trot":
      app.trot = i
    case "pounce":
      app.pounce = i
    }
  }
  hop, _ := mech.bone_find(rig, "hop.hop")
  look, _ := mech.bone_find(rig, "look")
  app.ahead, _ = mech.channel_find(rig, hop, .MOVE_Z)
  app.yaw, _ = mech.channel_find(rig, look, .ROTATE_Y)
  app.pitch, _ = mech.channel_find(rig, look, .ROTATE_X)
  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 18, target = {0, 2, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  for b in app.bindings do delete(b)
  delete(app.bindings)
  delete(app.units)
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
  app.orbit.target = app.position + {0, 2, 0}
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  plays := make([dynamic]mech.Play, context.temp_allocator)
  if app.pouncing {
    app.clock += dt
    app.pouncing = app.clock < mech.clip_length(app.rig.clips[app.pounce])
    append(&plays, mech.Play{app.pounce, app.bindings[app.pounce], app.clock, 1, false, false})
  } else if app.walking {
    stride(app, dt)
    for k, i in ([2]int{app.walk, app.trot}) {
      weight := app.pace if i == 1 else 1 - app.pace
      append(&plays, mech.Play{k, app.bindings[k], app.phase * mech.clip_length(app.rig.clips[k]), weight, true, false})
    }
  }
  values := make([]f32, len(app.rig.channels), context.temp_allocator)
  mech.mix(app.rig, plays[:], values)
  if !app.pouncing do mech.rig_override(values, app.ahead, app.rig.channels[app.ahead].base, 1)
  look(app, values)
  place(app, values)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

// stride steps the cycles on at one phase and carries the tiger as far as their root motion goes, turning as it goes.
stride :: proc(app: ^App, dt: f32) {
  walk, trot := app.rig.clips[app.walk], app.rig.clips[app.trot]
  from := app.phase
  app.phase += dt / math.lerp(mech.clip_length(walk), mech.clip_length(trot), app.pace)
  travel := math.lerp(
    mech.clip_travel(walk, app.bindings[app.walk], app.ahead, from * mech.clip_length(walk), app.phase * mech.clip_length(walk)),
    mech.clip_travel(trot, app.bindings[app.trot], app.ahead, from * mech.clip_length(trot), app.phase * mech.clip_length(trot)),
    app.pace,
  )
  app.heading += app.turn * travel
  app.position += travel * [3]f32{math.sin(app.heading), 0, math.cos(app.heading)}
}

look :: proc(app: ^App, values: []f32) {
  eye := render.main_camera(&app.renderer).position
  to := eye - (app.position + {0, 2.5, 0})
  bearing := math.atan2(to.x, to.z) - app.heading
  bearing = math.atan2(math.sin(bearing), math.cos(bearing))
  rise := math.atan2(to.y, math.hypot(to.x, to.z))
  weight: f32 = 1 if app.looking else 0
  mech.rig_override(values, app.yaw, bearing, weight)
  mech.rig_override(values, app.pitch, rise, weight)
}

place :: proc(app: ^App, values: []f32) {
  rig := app.rig
  mech.rig_drive(rig, values)
  root := linalg.matrix4_from_trs_f32(app.position, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
  bones := make([]mech.Mat, len(rig.bones), context.temp_allocator)
  nodes := make([]mech.Mat, len(rig.nodes), context.temp_allocator)
  mech.bones_world(rig, values, root, bones)
  mech.nodes_world(rig, bones, nodes)
  mechdraw.drawer_add(&app.drawer, rig, nodes, app.units, PALETTE[:])
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  if debugui.window(&app.debug, "Tiger", {20, 20, 260, 170}) {
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Walking", &app.walking)
    mu.checkbox(ctx, "Look at me", &app.looking)
    if .SUBMIT in mu.button(ctx, "Pounce") do app.pouncing, app.clock = true, 0
    mu.layout_row(ctx, {80, -1}, 0)
    mu.label(ctx, "walk/trot")
    mu.slider(ctx, &app.pace, 0, 1, 0, "%.2f")
    mu.label(ctx, "turn")
    mu.slider(ctx, &app.turn, -0.6, 0.6, 0, "%.2f")
  }
}
