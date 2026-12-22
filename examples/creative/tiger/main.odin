// Tiger: a mech tiger loaded from its rig, walking and pouncing by cycles keyed on its control bones (mech.mix), its legs,
// spine, tail and head reaching for them (mech.rig_drive, mech.rig_solve), its head turned to the camera by moving its
// look control (mech.rig_override), drawn by mechdraw.Drawer.
package main

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:slice"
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
FPS :: 24
STRIDE :: 0.8
STANCE :: 22
LOOK_REACH :: 1.5
LOOK_YAW :: 1.2
LOOK_PITCH :: 0.6
LOOK_FADE :: 1.0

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
  pose:     []f32,
  controls: [dynamic]int,
  walk:     int,
  pounce:   int,
  head:     int,
  look:     [3]int,
  turn:     f32,
  heading:  f32,
  position: [3]f32,
  phase:    f32,
  clock:    f32,
  frame:    f32,
  walking:  bool,
  pouncing: bool,
  looking:  bool,
  by_hand:  bool,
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
  for clip, i in rig.clips {
    switch clip.name {
    case "Walk":
      app.walk = i
    case "Pounce":
      app.pounce = i
    }
  }
  app.pose = mech.rig_values(rig)
  for clip in rig.clips do for c in clip.curves {
    if !slice.contains(app.controls[:], int(c.slot)) do append(&app.controls, int(c.slot))
  }
  app.head, _ = mech.piece_find(rig, "head")
  for axis, k in ([3]mech.Axis{.MOVE_X, .MOVE_Y, .MOVE_Z}) do app.look[k], _ = mech.piece_slot(rig, "look", axis)
  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 2.5, target = {0, 0.6, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  delete(app.looks)
  delete(app.pose)
  delete(app.controls)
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
  app.orbit.target = app.position + {0, 0.6, 0}
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  values := make([]f32, len(app.rig.pieces) * mech.AXES, context.temp_allocator)
  if app.by_hand {
    copy(values, app.pose)
  } else {
    pose_clips(app, dt, values)
    copy(app.pose, values)
  }
  place(app, values)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

// pose_clips poses `values` as the clips play, the head turned to the camera.
pose_clips :: proc(app: ^App, dt: f32, values: []f32) {
  plays := make([dynamic]mech.Play, context.temp_allocator)
  if app.pouncing {
    app.clock += dt
    app.pouncing = app.clock < mech.clip_length(app.rig.clips[app.pounce])
    append(&plays, mech.Play{app.pounce, app.clock, 1, false, false})
    app.frame = app.clock * FPS
  } else if app.walking {
    stride(app, dt)
    walk := app.rig.clips[app.walk]
    append(&plays, mech.Play{app.walk, app.phase * mech.clip_length(walk), 1, true, false})
    app.frame = app.phase * mech.clip_length(walk) * FPS
  }
  mech.mix(app.rig, plays[:], values)
  look(app, values)
}

// stride steps the walk cycle on and carries the tiger the length of the stride its planted paws glide back in each stance.
stride :: proc(app: ^App, dt: f32) {
  walk := app.rig.clips[app.walk]
  app.phase += dt / mech.clip_length(walk)
  travel := dt * FPS * STRIDE / STANCE
  app.heading += app.turn * travel
  app.position += travel * [3]f32{math.sin(app.heading), 0, math.cos(app.heading)}
}

// look puts the look control `LOOK_REACH` from the head toward the camera, no further round than the head turns, and lets
// it go as the camera passes behind, where the head has no best way to face.
look :: proc(app: ^App, values: []f32) {
  if !app.looking || app.pouncing do return
  rig := app.rig
  root := root_of(app)
  mech.rig_drive(rig, values, app.frame)
  world := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  mech.pieces_world(rig, values, root, world)
  head := mech.mat_position(world[app.head])
  eye := render.main_camera(&app.renderer).position
  gaze := linalg.normalize(mech.mat_vector(linalg.inverse(root), eye - head))
  yaw, pitch := math.atan2(gaze.x, gaze.z), math.asin(gaze.y)
  turn, tilt := clamp(yaw, -LOOK_YAW, LOOK_YAW), clamp(pitch, -LOOK_PITCH, LOOK_PITCH)
  toward := [3]f32{math.sin(turn) * math.cos(tilt), math.sin(tilt), math.cos(turn) * math.cos(tilt)}
  aim := head + mech.mat_vector(root, toward) * LOOK_REACH
  piece := rig.pieces[app.look[0] / mech.AXES]
  at := linalg.inverse(root * mech.piece_rest(rig.pieces[0])) * [4]f32{aim.x, aim.y, aim.z, 1}
  slide := linalg.inverse(mech.euler_matrix(piece.rest_turn, .XYZ)) * [4]f32{at.x - piece.rest_at.x, at.y - piece.rest_at.y, at.z - piece.rest_at.z, 0}
  weight := clamp((math.PI - abs(yaw)) / (math.PI - LOOK_FADE), 0, 1)
  for k in 0 ..< 3 do mech.rig_override(values, app.look[k], slide[k], weight)
}

root_of :: proc(app: ^App) -> mech.Mat {
  return linalg.matrix4_from_trs_f32(app.position, linalg.quaternion_angle_axis_f32(app.heading, {0, 1, 0}), 1)
}

place :: proc(app: ^App, values: []f32) {
  rig := app.rig
  mech.rig_drive(rig, values, app.frame)
  root := root_of(app)
  mech.rig_solve(rig, values, root)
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
  if debugui.window(&app.debug, "Pose", {830, 20, 430, 680}, {.RIGHT, .TOP}) {
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Pose by hand", &app.by_hand)
    mu.layout_row(ctx, {230, -1}, 0)
    for slot in app.controls {
      piece, axis := slot / mech.AXES, mech.Axis(slot % mech.AXES)
      p := app.rig.pieces[piece]
      lo, hi := p.lo[axis], p.hi[axis]
      if lo >= hi do lo, hi = control_range(axis)
      mu.label(ctx, fmt.tprintf("%s %v", p.name, axis))
      mu.push_id(ctx, uintptr(slot))
      if .CHANGE in mu.slider(ctx, &app.pose[slot], lo, hi, 0, "%.2f") do app.by_hand = true
      mu.pop_id(ctx)
    }
  }
  if debugui.window(&app.debug, "Tiger", {20, 20, 260, 170}) {
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "Walking", &app.walking)
    mu.checkbox(ctx, "Look at me", &app.looking)
    if .SUBMIT in mu.button(ctx, "Pounce") do app.pouncing, app.clock = true, 0
    mu.layout_row(ctx, {80, -1}, 0)
    mu.label(ctx, "turn")
    mu.slider(ctx, &app.turn, -0.6, 0.6, 0, "%.2f")
  }
}

// control_range is how far a slider turns or slides an axis no stops hold.
control_range :: proc(axis: mech.Axis) -> (lo, hi: f32) {
  #partial switch axis {
  case .MOVE_X, .MOVE_Y, .MOVE_Z:
    return -4, 4
  }
  return -math.PI, math.PI
}
