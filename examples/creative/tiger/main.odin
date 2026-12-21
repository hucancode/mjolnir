// Tiger: a mech tiger loaded from its rig, walking and trotting by keyed cycles mixed at one phase (mech.mix),
// carried by their root motion (mech.clip_travel), its head turned to the camera by its look control
// (mech.rig_override), its paws standing on the ground (mech.feet_plant), drawn by mechdraw.Drawer.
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
CONTACT :: 0.25
PAWS := [?][2]string{{"%s_hthigh.hip#0", "%s_hhub.knuckle"}, {"%s_fscap.roll", "%s_fhub.knuckle"}}

PALETTE := [?][3]f32{{0.28, 0.28, 0.31}, {0.4, 0.4, 0.44}, {0.22, 0.22, 0.25}}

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
  feet:     [dynamic]mech.Foot,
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
  app.turn = 0.1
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
  materials: map[string]mechdraw.Material
  defer delete(materials)
  materials["fur"] = {color = {0.93, 0.45, 0.1}}
  materials["fur_dark"] = {color = {0.8, 0.34, 0.07}}
  materials["stripe"] = {color = {0.12, 0.09, 0.08}}
  materials["cream"] = {color = {0.96, 0.9, 0.76}}
  materials["claw"] = {color = {0.85, 0.82, 0.72}}
  app.looks = mechdraw.drawer_rig(&app.drawer, r, rig, materials)
  for paw in PAWS do for side in ([]string{"l", "r"}) {
    foot, found := mech.foot_make(rig, fmt.tprintf(paw[0], side), fmt.tprintf(paw[1], side))
    if !found do return .FAIL
    append(&app.feet, foot)
  }
  for clip, i in rig.clips {
    switch clip.name {
    case "walk":
      app.walk = i
    case "trot":
      app.trot = i
    case "pounce":
      app.pounce = i
    }
  }
  app.ahead, _ = mech.piece_slot(rig, "hop", .MOVE_Z)
  app.yaw, _ = mech.piece_slot(rig, "look", .ROTATE_Y)
  app.pitch, _ = mech.piece_slot(rig, "look", .ROTATE_X)
  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 18, target = {0, 2, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  delete(app.looks)
  for &foot in app.feet do mech.foot_destroy(&foot)
  delete(app.feet)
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
    append(&plays, mech.Play{app.pounce, app.clock, 1, false, false})
  } else if app.walking {
    stride(app, dt)
    for k, i in ([2]int{app.walk, app.trot}) {
      weight := app.pace if i == 1 else 1 - app.pace
      append(&plays, mech.Play{k, app.phase * mech.clip_length(app.rig.clips[k]), weight, true, false})
    }
  }
  values := make([]f32, len(app.rig.pieces) * mech.AXES, context.temp_allocator)
  mech.mix(app.rig, plays[:], values)
  if !app.pouncing do mech.rig_override(values, app.ahead, mech.rig_values(app.rig, context.temp_allocator)[app.ahead], 1)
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
    mech.clip_travel(walk, app.ahead, from * mech.clip_length(walk), app.phase * mech.clip_length(walk)),
    mech.clip_travel(trot, app.ahead, from * mech.clip_length(trot), app.phase * mech.clip_length(trot)),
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
  mech.feet_plant(rig, app.feet[:], values, root, CONTACT)
  world := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  nodes := make([]mech.Mat, len(rig.nodes), context.temp_allocator)
  mech.pieces_world(rig, values, root, world)
  mech.nodes_world(rig, world, nodes)
  mechdraw.drawer_add(&app.drawer, nodes, app.looks, PALETTE[:])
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
