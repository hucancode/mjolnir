// Tiger: a mech tiger on a mech.Rig, its four legs walked by mech.gait_step over a circle, drawn by mechdraw.Drawer.
package main

import "core:log"
import "core:math"
import "core:math/linalg"
import mu "vendor:microui"
import "mjolnir"
import "mjolnir/animation"
import "mjolnir/debugui"
import "mjolnir/input"
import "mjolnir/mech"
import "mjolnir/mechdraw"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

MAX_PIECES :: 1024

PALETTE := [?][4]f32{{0.93, 0.45, 0.1, 1}, {0.85, 0.38, 0.08, 1}, {0.97, 0.6, 0.2, 1}, {0.95, 0.9, 0.78, 1}, {0.2, 0.15, 0.12, 1}}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  model:    mech.Model,
  body:     mech.Body,
  stance:   []f32,
  standing: []mech.Mat,
  height:   f32,
  strides:  []animation.Stride,
  units:    []i32,
  gait:     mech.Gait,
  speed:    f32,
  turn:     f32,
  heading:  f32,
  position: [3]f32,
  time:     f32,
  walking:  bool,
  clip:     int,
  clipping: bool,
  bindings: [][]mech.Binding,
  clock:    f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.speed = 1.5
  app.turn = 0.3
  app.position = {-app.speed / app.turn, 0, 0}
  app.walking = true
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
  if !mechdraw.drawer_init(&app.drawer, r, MAX_PIECES) do return .FAIL
  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {40, 0.05, 40})
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 8, radius = 30)), {0, 8, 0})
  model, loaded := mech.model_load(#load("assets/tiger.mech"))
  if !loaded do return .FAIL
  app.model = model
  app.clipping = len(model.clips) > 0
  app.walking = !app.clipping
  app.body = mech.model_build(model)
  app.stance = mech.stance_values(app.body, model.pose, context.allocator)
  app.standing = mech.body_rest(app.body, app.stance, context.allocator)
  for l in app.body.legs {
    sole := mech.mat_point(app.standing[l.chain[l.count - 1]], l.sole).y
    app.height = min(app.height, sole)
    for k in 0 ..< l.count do app.standing[l.chain[k]][1, 3] -= sole
  }
  app.strides = make([]animation.Stride, len(app.body.legs))
  app.units = make([]i32, len(app.body.units))
  for u, i in app.body.units do app.units[i] = i32(mechdraw.drawer_unit(&app.drawer, r, mech.unit_mesh(u.unit, u.param, false)))
  app.gait = model.gait
  app.bindings = make([][]mech.Binding, len(model.clips))
  for clip, i in model.clips do app.bindings[i] = mech.clip_bind(app.body, clip)
  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 18, target = {0, 2, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  mech.body_destroy(&app.body)
  delete(app.stance)
  delete(app.standing)
  delete(app.strides)
  for b in app.bindings do delete(b)
  delete(app.bindings)
  delete(app.units)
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
  if app.clipping do app.clock += dt
  if app.walking do walk(app, dt)
  place(app, dt if app.walking else 0)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

walk :: proc(app: ^App, dt: f32) {
  app.time += dt
  app.heading += app.turn * dt
  app.position += app.speed * dt * [3]f32{math.sin(app.heading), 0, math.cos(app.heading)}
}

place :: proc(app: ^App, dt: f32) {
  rig := app.body.rig
  values := make([]f32, rig.values, context.temp_allocator)
  copy(values, app.stance)
  world := make([]mech.Mat, len(rig.frames), context.temp_allocator)
  live := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  root := linalg.matrix4_from_trs_f32(app.position - {0, app.height, 0}, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
  mech.frames_world(rig, values, root, world)
  if app.clipping {
    mech.clip_sample(app.model.clips[app.clip], app.bindings[app.clip], app.clock, values)
    mech.frames_world(rig, values, root, world)
  } else {
    mech.gait_step(rig, app.body.legs[:], app.strides, app.gait, app.standing, world, root, app.speed, dt, values)
  }
  mech.followers_copy(app.body, values)
  mech.frames_world(rig, values, root, world)
  mech.pieces_world(rig, world, live)
  mechdraw.drawer_add(&app.drawer, rig, live, PALETTE[:], units = app.units)
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  if debugui.window(&app.debug, "Tiger", {20, 20, 290, 310}) {
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Walking", &app.walking)
    if len(app.model.clips) > 0 {
      mu.checkbox(ctx, app.model.clips[app.clip].name, &app.clipping)
    }
    mu.layout_row(ctx, {100, -1}, 0)
    slider(ctx, "speed", &app.speed, 0.2, 6)
    slider(ctx, "turn", &app.turn, -1.5, 1.5)
    slider(ctx, "stride", &app.gait.stride, 0.4, 3)
    slider(ctx, "swing", &app.gait.swing, 0.1, 0.6)
    slider(ctx, "height", &app.gait.height, 0, 1.2)
    slider(ctx, "shrug", &app.gait.shrug, 0, 1)
    slider(ctx, "foot", &app.gait.foot, 0, 1)
    slider(ctx, "toe", &app.gait.toe, 0, 1.2)
    slider(ctx, "lean", &app.gait.lean, 0, 1)
  }
}

slider :: proc(ctx: ^mu.Context, label: string, value: ^f32, lo, hi: f32) {
  mu.label(ctx, label)
  mu.slider(ctx, value, lo, hi, 0, "%.2f")
}
