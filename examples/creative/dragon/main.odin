// Dragon: a mech dragon bolted together from primitives on a mech.Rig, riding a loop (its spine a mech Spline IK control fitted along handles set on the loop),
// assembling out of its scattered nodes, drawn by mechdraw.Drawer. Ported from the mech playground on
// hucancode.com.
package main

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import mu "vendor:microui"
import "mjolnir"
import "mjolnir/debugui"
import "mjolnir/geometry"
import "mjolnir/input"
import "mjolnir/mech"
import "mjolnir/mechdraw"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

DEG :: math.PI / 180
HPI :: math.PI / 2
LAP_SECONDS :: 4
BUILD_SECONDS :: 6
STROKES :: 4
SWING :: 22 * DEG
BEND :: 20 * DEG
MAX_NODES :: 4096
HANDLES :: 11
SPACING :: 2.6

LOOP := [?][3]f32{{7.8, 5.5, 0}, {5.5, 2.7, 5.5}, {0, 5.2, 7.7}, {-5.5, 2.5, 5.5}, {-7.8, 5.6, 0}, {-5.5, 2.6, -5.5}, {0, 5.0, -7.7}, {5.5, 2.8, -5.5}}

PALETTE := [?][3]f32 {
  {0.75, 0.22, 0.17},
  {0.9, 0.49, 0.13},
  {0.95, 0.77, 0.06},
  {0.49, 0.8, 0.18},
  {0.15, 0.68, 0.38},
  {0.1, 0.74, 0.61},
  {0.2, 0.6, 0.86},
  {0.17, 0.35, 0.63},
  {0.56, 0.27, 0.68},
  {0.83, 0.33, 0.64},
  {0.78, 0.63, 0.4},
  {0.55, 0.43, 0.39},
  {0.58, 0.65, 0.65},
  {0.36, 0.43, 0.49},
  {0.91, 0.89, 0.85},
  {0.22, 0.28, 0.31},
}

Pose :: struct {
  offset, jaw, arm_swing, elbow, leg_swing, knee: f32,
}

REST_POSE :: Pose{0, 12 * DEG, math.PI / 6, math.PI / 4, -25 * DEG, 35 * DEG}

Move :: enum u8 {
  JAW,
  ARM,
  LEG,
  ELBOW,
  KNEE,
}

Limb :: struct {
  piece: string,
  axis:  mech.Axis,
  move:  Move,
  sign:  f32,
  phase: f32,
}

LIMBS := [?]Limb {
  {"jaw.jaw", .ROTATE_X, .JAW, 1, 0},
  {"arm_l.shoulder#0", .ROTATE_Y, .ARM, 1, 0},
  {"forearm_l.elbow", .ROTATE_X, .ELBOW, 1, 0},
  {"arm_r.shoulder#0", .ROTATE_Y, .ARM, -1, 0.5},
  {"forearm_r.elbow", .ROTATE_X, .ELBOW, 1, 0.5},
  {"thigh_l.hip#0", .ROTATE_Y, .LEG, 1, 0.5},
  {"shin_l.knee", .ROTATE_X, .KNEE, 1, 0.5},
  {"thigh_r.hip#0", .ROTATE_Y, .LEG, -1, 0},
  {"shin_r.knee", .ROTATE_X, .KNEE, 1, 0},
}

Driven :: struct {
  slot:       int,
  using limb: Limb,
}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  loop:     geometry.Arc([3]f32),
  total:    f32,
  rig:      mech.Rig,
  looks:    []mechdraw.Look,
  handles:  [HANDLES][3]int,
  head:     [3]int,
  driven:   []Driven,
  drawer:   mechdraw.Drawer,
  build:    struct {
    t:       f32,
    playing: bool,
    // the pieces when the build began: where the parts park, fixed in the world
    begun:   [dynamic]mech.Mat,
  },
  pose:     Pose,
  seed:     u32,
  autoplay: bool,
  spin:     f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.pose = REST_POSE
  app.autoplay = true
  app.spin = 0.3
  app.seed = rand.uint32()
  app.build.playing = true
  if !platform.init(&app.platform, 1280, 720, "Dragon") do return
  if !render.init(&app.renderer, app.platform.window) do return
  if !world.init(&app.scene) do return
  if !geometry.arc_init(&app.loop, LOOP[:], closed = true, samples = 2048) do return
  app.total = geometry.arc_length(app.loop)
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

  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {24, 0.05, 24})
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 40, radius = 20)), {0, 4, 0})
  if !build(app) do return .FAIL
  app.looks = mechdraw.drawer_rig(&app.drawer, r, app.rig)

  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 20, target = {0, 3, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  mech.rig_destroy(&app.rig)
  delete(app.build.begun)
  delete(app.looks)
  delete(app.driven)
  geometry.destroy(&app.loop)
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
  dragging := !app.input.mouse_captured && input.mouse_down(&app.input, .LEFT)
  if !dragging do app.orbit.yaw += app.spin * dt * 0.5
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)

  if app.autoplay do app.pose.offset = math.mod(app.pose.offset + dt / LAP_SECONDS, 1)
  if app.build.playing do app.build.t = min(1, app.build.t + dt / BUILD_SECONDS)
  app.build.playing &= app.build.t < 1
  place(app)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

// place poses the dragon at its loop offset: the spine on the loop, the limbs and jaw by the pose,
// every node on its piece, or flying to it while it assembles.
place :: proc(app: ^App) {
  rig := app.rig
  values := mech.rig_values(rig, context.temp_allocator)
  world := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  live := make([]mech.Mat, len(rig.nodes), context.temp_allocator)
  ride(app, app.pose, values)
  lay(app, values)
  mech.rig_drive(rig, values)
  mech.rig_solve(rig, values, mech.IDENTITY)
  mech.pieces_world(rig, values, mech.IDENTITY, world)
  mech.nodes_world(rig, world, live)
  placed := live
  if app.build.t == 0 || len(app.build.begun) != len(world) {
    resize(&app.build.begun, len(world))
    copy(app.build.begun[:], world)
  }
  if app.build.t < 1 {
    placed = make([]mech.Mat, len(rig.nodes), context.temp_allocator)
    mech.assemble(rig, world, app.build.begun[:], app.build.t, mech.ASSEMBLY, placed)
  }
  mechdraw.drawer_add(&app.drawer, placed, app.looks, PALETTE[:], seed = app.seed)
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  if debugui.window(&app.debug, "Dragon", {20, 20, 290, 180}) {
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Autoplay", &app.autoplay)
    mu.layout_row(ctx, {110, -1}, 0)
    mu.label(ctx, "loop offset")
    mu.slider(ctx, &app.pose.offset, 0, 1, 0, "%.2f")
    mu.label(ctx, "spin")
    mu.slider(ctx, &app.spin, 0, 3, 0, "%.1f")
    mu.layout_row(ctx, {-1}, 0)
    if .SUBMIT in mu.button(ctx, "New colors") {
      app.seed = rand.uint32()
    }
    mu.layout_row(ctx, {110, -1}, 0)
    if .SUBMIT in mu.button(ctx, "Assemble") do app.build.t, app.build.playing = 0, true
    if .CHANGE in mu.slider(ctx, &app.build.t, 0, 1, 0, "%.2f") do app.build.playing = false
  }
  if debugui.window(&app.debug, "Rig", {970, 20, 290, 200}, {.RIGHT, .TOP}) {
    mu.layout_row(ctx, {110, -1}, 0)
    angle_slider(ctx, "jaw open", &app.pose.jaw, 0, 45)
    angle_slider(ctx, "arm swing", &app.pose.arm_swing, -180, 180)
    angle_slider(ctx, "elbow bend", &app.pose.elbow, 0, 70)
    angle_slider(ctx, "leg swing", &app.pose.leg_swing, -60, 60)
    angle_slider(ctx, "knee bend", &app.pose.knee, 0, 60)
    mu.layout_row(ctx, {-1}, 0)
    if .SUBMIT in mu.button(ctx, "Reset") {
      offset := app.pose.offset
      app.pose = REST_POSE
      app.pose.offset = offset
    }
  }
}

angle_slider :: proc(ctx: ^mu.Context, label: string, value: ^f32, lo, hi: f32) {
  mu.label(ctx, label)
  degrees := value^ / DEG
  if .CHANGE in mu.slider(ctx, &degrees, lo, hi, 1, "%.0f") do value^ = degrees * DEG
}

build :: proc(app: ^App) -> bool {
  rig, error, loaded := mech.rig_load(#load("assets/dragon.mech"))
  if !loaded {
    log.error(error)
    return false
  }
  app.rig = rig
  for axis, k in ([3]mech.Axis{.MOVE_X, .MOVE_Y, .MOVE_Z}) {
    app.head[k], _ = mech.piece_slot(rig, "root", axis)
    for h in 0 ..< HANDLES do app.handles[h][k], _ = mech.piece_slot(rig, fmt.tprintf("loop_%d", h), axis)
  }
  app.driven = make([]Driven, len(LIMBS))
  for limb, i in LIMBS {
    slot, _ := mech.piece_slot(rig, limb.piece, limb.axis)
    app.driven[i] = {slot, limb}
  }
  return true
}

// lay puts the head on the loop and a handle of the spine's curve every SPACING behind it.
lay :: proc(app: ^App, values: []f32) {
  head := (app.pose.offset - math.floor(app.pose.offset)) * app.total
  for h in 0 ..< HANDLES {
    behind := head - f32(h) * SPACING
    at := geometry.arc_sample_uniform(app.loop, behind - math.floor(behind / app.total) * app.total)
    for k in 0 ..< 3 do values[app.handles[h][k]] = at[k]
    if h == 0 {
      root := app.rig.pieces[0]
      slide := linalg.inverse(mech.euler_matrix(root.rest_turn, .XYZ)) * [4]f32{at.x, at.y, at.z, 0}
      for k in 0 ..< 3 do values[app.head[k]] = slide[k]
    }
  }
}

// ride poses the dragon's limbs striding and its jaw open by `pose` into `values`.
ride :: proc(app: ^App, pose: Pose, values: []f32) {
  for d in app.driven {
    phase := (pose.offset * STROKES + d.phase) * 2 * math.PI
    swing := SWING * math.sin(phase)
    bend := BEND * math.sin(phase - HPI)
    switch d.move {
    case .JAW:
      values[d.slot] = pose.jaw
    case .ARM:
      values[d.slot] = d.sign * (pose.arm_swing + swing)
    case .LEG:
      values[d.slot] = d.sign * (pose.leg_swing + swing)
    case .ELBOW:
      values[d.slot] = pose.elbow + bend
    case .KNEE:
      values[d.slot] = pose.knee + bend
    }
  }
}
