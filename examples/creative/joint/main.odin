// Joint: a chain of parts hung one under another, each joined to the one above by a mate, to look at one joint at a
// time. Sliders turn each joint and set the room for hardware between look and frame, the base and the padding of the
// mates; checkboxes free the axes a part turns about, and the pivots are marked with wireframe cubes. Parts that overlap
// are pinned together, as far as the overlap slider sinks one into the other.
// Drawn by mechdraw.Drawer.
package main

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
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
MAX_JOINTS :: 4
PALETTE := [?][3]f32{{0.2, 0.2, 0.23}, {0.32, 0.32, 0.36}, {0.78, 0.22, 0.12}, {0.15, 0.55, 0.8}}

Params :: struct {
  joints:  f32,
  link:    f32,
  width:   f32,
  gap:     f32,
  base:    f32,
  padding: f32,
  overlap: f32,
  markers: f32,
  x, y, z: bool,
}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  arena:    virtual.Arena,
  rig:      mech.Rig,
  pieces:   []mech.Piece,
  looks:    []mechdraw.Look,
  problems: int,
  params:   Params,
  made:     Params,
  angles:   [MAX_JOINTS]f32,
  sweep:    bool,
  time:     f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.params = {joints = 2, link = 0.4, width = 0.3, gap = 0.15, markers = 0.04, x = true}
  if !platform.init(&app.platform, 1280, 720, "Joint") do return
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
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 10, radius = 40)), {0, 6, 2})
  if !debugui.init(&app.debug, r) do return .FAIL
  if !mechdraw.drawer_init(&app.drawer, r, MAX_NODES) do return .FAIL
  if !build(app) do return .FAIL
  app.orbit = {yaw = 0.7, pitch = 0.2, distance = 1.6, target = {0, 1.8, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  world.shutdown(&app.scene)
  debugui.shutdown(&app.debug)
  render.shutdown(&app.renderer)
  platform.shutdown(&app.platform)
  free(app)
}

pieces_of :: proc(p: Params) -> []mech.Piece {
  count := int(p.joints + 0.5)
  out := make([dynamic]mech.Piece, context.temp_allocator)
  gap := p.gap
  for k in 0 ..= count {
    piece := mech.Piece {
      name   = "base" if k == 0 else fmt.tprintf("j%d", k - 1),
      parent = i32(k - 1),
      unit   = .BOX,
    }
    height := p.link
    if k == 0 {
      piece.centre = {0, height / 2, 0}
      piece.size = {p.width, height, p.width}
    } else {
      piece.centre = {0, -gap - height / 2, 0}
      piece.size = {p.width, height, p.width}
    }
    append(&out, piece)
  }
  for k in 1 ..= count {
    parent := out[k - 1]
    below := parent.centre.y - parent.size.y / 2 - gap
    out[k].rest_at = {0, below - p.overlap, 0}
    if p.x do out[k].free += {.ROTATE_X}
    if p.y do out[k].free += {.ROTATE_Y}
    if p.z do out[k].free += {.ROTATE_Z}
    out[k].mate = {base = p.base, padding = p.padding}
  }
  return out[:]
}

build :: proc(app: ^App) -> bool {
  if app.rig.pieces != nil {
    delete(app.looks)
    virtual.arena_destroy(&app.arena)
  }
  if virtual.arena_init_growing(&app.arena) != nil do return false
  app.pieces = pieces_of(app.params)
  error: string
  ok: bool
  app.rig, error, ok = mech.rig_make(app.pieces, allocator = virtual.arena_allocator(&app.arena))
  if !ok {
    log.error(error)
    return false
  }
  app.problems = len(mech.rig_check(app.rig, context.temp_allocator))
  app.looks = mechdraw.drawer_rig(&app.drawer, &app.renderer, app.rig)
  app.made = app.params
  return true
}

turn_joint :: proc(app: ^App, values: []f32, k: int, angle: f32) {
  for axis in app.pieces[k + 1].free do if axis <= .ROTATE_Z do values[mech.slot_of(k + 1, axis)] = angle
}

update :: proc(app: ^App, dt: f32) {
  render.lock(&app.renderer)
  platform.read_input(&app.platform, &app.input)
  panel(app)
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  if app.made != app.params do build(app)
  app.time += dt
  count := int(app.params.joints + 0.5)
  values := mech.rig_values(app.rig, context.temp_allocator)
  world := make([]mech.Mat, len(app.rig.pieces), context.temp_allocator)
  for k in 0 ..< count {
    angle := app.angles[k]
    if app.sweep do angle += 0.8 * math.sin(app.time * (1 + 0.37 * f32(k)))
    turn_joint(app, values, k, angle)
  }
  mech.rig_drive(app.rig, values)
  root := linalg.matrix4_translate_f32([3]f32{0, 2, 0})
  placed := make([]mech.Mat, len(app.rig.nodes), context.temp_allocator)
  mech.pieces_world(app.rig, values, root, world)
  mech.nodes_world(app.rig, world, placed)
  if app.params.markers > 0 do for k in 0 ..< count {
    render.debug_cube(&app.renderer, mech.mat_position(world[k + 1]), linalg.quaternion_from_matrix4_f32(world[k + 1]), app.params.markers / 2, bypass_depth = true)
  }
  mechdraw.drawer_add(&app.drawer, placed, app.looks, PALETTE[:])
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  p := &app.params
  if debugui.window(&app.debug, "Joint", {20, 20, 340, 490}) {
    mu.layout_row(ctx, {110, -1}, 0)
    mu.label(ctx, "joints")
    mu.slider(ctx, &p.joints, 1, MAX_JOINTS, 1, "%.0f")
    mu.label(ctx, "part length")
    mu.slider(ctx, &p.link, 0.1, 0.8, 0, "%.2f")
    mu.label(ctx, "thickness")
    mu.slider(ctx, &p.width, 0.1, 0.6, 0, "%.2f")
    mu.label(ctx, "gap")
    mu.slider(ctx, &p.gap, 0, 0.3, 0, "%.2f")
    mu.label(ctx, "base")
    mu.slider(ctx, &p.base, 0, 0.5, 0, "%.2f")
    mu.label(ctx, "padding")
    mu.slider(ctx, &p.padding, 0, 0.05, 0, "%.3f")
    mu.label(ctx, "overlap")
    mu.slider(ctx, &p.overlap, 0, 0.2, 0, "%.2f")
    mu.label(ctx, "pivot marks")
    mu.slider(ctx, &p.markers, 0, 0.1, 0, "%.3f")
    for k in 0 ..< int(p.joints + 0.5) {
      mu.label(ctx, fmt.tprintf("joint %d", k))
      mu.slider(ctx, &app.angles[k], -1.6, 1.6, 0, "%.2f")
    }
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "turn about x", &p.x)
    mu.checkbox(ctx, "turn about y", &p.y)
    mu.checkbox(ctx, "turn about z", &p.z)
    mu.checkbox(ctx, "sweep", &app.sweep)
    mu.label(ctx, fmt.tprintf("%d pieces, %d nodes", len(app.rig.pieces), len(app.rig.nodes)))
    mu.label(ctx, fmt.tprintf("problems: %d", app.problems))
  }
}
