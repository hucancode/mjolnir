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
  tiger:    Mech,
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
  app.tiger = mech_build(TIGER)
  app.stance = stance_values(app.tiger, TIGER, context.allocator)
  app.standing = mech_rest(app.tiger, app.stance, context.allocator)
  for l in app.tiger.legs {
    sole := mech.mat_point(app.standing[l.chain[l.count - 1]], l.sole).y
    app.height = min(app.height, sole)
    for k in 0 ..< l.count do app.standing[l.chain[k]][1, 3] -= sole
  }
  app.strides = make([]animation.Stride, len(app.tiger.legs))
  app.units = make([]i32, len(app.tiger.units))
  for u, i in app.tiger.units do app.units[i] = i32(mechdraw.drawer_unit(&app.drawer, r, unit_mesh(u.unit, u.param, false)))
  g := TIGER.gait
  app.gait = {stride = g.stride, swing = g.swing, height = g.height, shrug = g.shrug, lean = g.lean, foot = g.foot, toe = g.toe, period = g.period}
  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 18, target = {0, 2, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  mech_destroy(&app.tiger)
  delete(app.stance)
  delete(app.standing)
  delete(app.strides)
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
  rig := app.tiger.body
  values := make([]f32, rig.values, context.temp_allocator)
  copy(values, app.stance)
  world := make([]mech.Mat, len(rig.frames), context.temp_allocator)
  live := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  root := linalg.matrix4_from_trs_f32(app.position - {0, app.height, 0}, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
  mech.frames_world(rig, values, root, world)
  mech.gait_step(rig, app.tiger.legs[:], app.strides, app.gait, app.standing, world, root, app.speed, dt, values)
  followers_copy(app.tiger, values)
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
