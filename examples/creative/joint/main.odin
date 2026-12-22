// Joint: the hardware of one joint between two boxes, as mechjoint makes it. Sliders set the boxes' sizes and how far each
// stands from the pivot, and pick the kind (hinge, ball, turntable, rail) and size (M, L, S); another moves the child through
// the joint's motion. Shows how much more room the size wanted than the faces leave.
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
import "mjolnir/mechdraw"
import "mjolnir/mechjoint"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

MAX_NODES :: 64
PIVOT :: [3]f32{0, 2, 0}
PALETTE := [?][3]f32{{0.2, 0.2, 0.23}, {0.32, 0.32, 0.36}, {0.78, 0.22, 0.12}, {0.15, 0.55, 0.8}}
PARENT_COLOR :: [3]f32{0.3, 0.3, 0.34}
CHILD_COLOR :: [3]f32{0.2, 0.5, 0.75}
HARDWARE_COLOR :: [3]f32{0.85, 0.35, 0.15}

BoxParams :: struct {
  size:  [3]f32,
  gap:   f32,
  shift: f32,
  round: bool,
}

Params :: struct {
  parent, child: BoxParams,
  kind, size:    f32,
}

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  drawer:   mechdraw.Drawer,
  units:    [mechjoint.Unit]i32,
  params:   Params,
  motion:   f32,
  sweep:    bool,
  time:     f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.params = {
    parent = {size = {1, 0.8, 1}, gap = 0.5},
    child  = {size = {1, 0.8, 1}, gap = 0.5},
  }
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
  for u in mechjoint.Unit do app.units[u] = i32(mechdraw.drawer_unit(&app.drawer, r, mechjoint.unit_mesh(u, 0)))
  app.orbit = {yaw = 0.7, pitch = 0.2, distance = 1.6, target = PIVOT}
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

// box_of is the box of `p` in the frame of its half: its face `gap` from the pivot, `side` (-1 parent, 1 child) of it.
box_of :: proc(p: BoxParams, side: f32) -> mechjoint.Box {
  return {{p.shift, side * (p.gap + p.size.y / 2), 0}, p.size, p.round}
}

// motion_of is where the child stands after moving `amount` through what `kind` allows.
motion_of :: proc(kind: mechjoint.Kind, amount: f32) -> mechjoint.Mat {
  switch kind {
  case .HINGE:
    return linalg.matrix4_rotate_f32(amount, {1, 0, 0})
  case .BALL:
    return linalg.matrix4_rotate_f32(amount, {1, 0, 0}) * linalg.matrix4_rotate_f32(0.5 * amount, {0, 0, 1})
  case .TURNTABLE:
    return linalg.matrix4_rotate_f32(2 * amount, {0, 1, 0})
  case .RAIL:
    return linalg.matrix4_translate_f32([3]f32{amount, 0, 0})
  }
  return linalg.MATRIX4F32_IDENTITY
}

update :: proc(app: ^App, dt: f32) {
  render.lock(&app.renderer)
  platform.read_input(&app.platform, &app.input)
  panel(app)
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  app.time += dt
  amount := app.motion + (0.8 * math.sin(app.time) if app.sweep else 0)
  kind, size := mechjoint.Kind(int(app.params.kind + 0.5)), mechjoint.Size(int(app.params.size + 0.5))
  parent, child := box_of(app.params.parent, -1), box_of(app.params.child, 1)
  shapes := make([dynamic]mechjoint.Shape, context.temp_allocator)
  mechjoint.joint_make(kind, size, parent, child, &shapes)
  root := linalg.matrix4_translate_f32(PIVOT)
  moved := root * motion_of(kind, amount)
  placed := make([dynamic]mechjoint.Mat, context.temp_allocator)
  looks := make([dynamic]mechdraw.Look, context.temp_allocator)
  add :: proc(placed: ^[dynamic]mechjoint.Mat, looks: ^[dynamic]mechdraw.Look, units: [mechjoint.Unit]i32, m: mechjoint.Mat, unit: mechjoint.Unit, color: [3]f32) {
    append(placed, m)
    append(looks, mechdraw.Look{units[unit], 0, mechdraw.Material{color, 0}})
  }
  for s in shapes do add(&placed, &looks, app.units, (moved if s.child else root) * s.local, s.unit, HARDWARE_COLOR)
  for b, k in ([2]mechjoint.Box{parent, child}) {
    unit: mechjoint.Unit = .CYLINDER if b.round else .BOX
    m := (moved if k == 1 else root) * linalg.matrix4_translate_f32(b.centre) * linalg.matrix4_scale_f32(b.size)
    add(&placed, &looks, app.units, m, unit, CHILD_COLOR if k == 1 else PARENT_COLOR)
  }
  mechdraw.drawer_add(&app.drawer, placed[:], looks[:], PALETTE[:])
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

box_panel :: proc(ctx: ^mu.Context, name: string, p: ^BoxParams) {
  mu.label(ctx, name)
  mu.layout_row(ctx, {110, -1}, 0)
  mu.label(ctx, "width")
  mu.slider(ctx, &p.size.x, 0.1, 2, 0, "%.2f")
  mu.label(ctx, "height")
  mu.slider(ctx, &p.size.y, 0.1, 2, 0, "%.2f")
  mu.label(ctx, "depth")
  mu.slider(ctx, &p.size.z, 0.1, 2, 0, "%.2f")
  mu.label(ctx, "gap to pivot")
  mu.slider(ctx, &p.gap, 0, 1.5, 0, "%.2f")
  mu.label(ctx, "shift")
  mu.slider(ctx, &p.shift, -1, 1, 0, "%.2f")
  mu.layout_row(ctx, {-1}, 0)
  mu.checkbox(ctx, "round", &p.round)
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  p := &app.params
  if debugui.window(&app.debug, "Joint", {20, 20, 340, 640}) {
    kind, size := mechjoint.Kind(int(p.kind + 0.5)), mechjoint.Size(int(p.size + 0.5))
    mu.layout_row(ctx, {110, -1}, 0)
    mu.label(ctx, fmt.tprintf("kind %v", kind))
    mu.slider(ctx, &p.kind, 0, 3, 1, "%.0f")
    mu.label(ctx, fmt.tprintf("size %v", size))
    mu.slider(ctx, &p.size, 0, 2, 1, "%.0f")
    mu.label(ctx, "motion")
    mu.slider(ctx, &app.motion, -1.6, 1.6, 0, "%.2f")
    mu.layout_row(ctx, {-1}, 0)
    mu.checkbox(ctx, "sweep", &app.sweep)
    box_panel(ctx, "parent", &p.parent)
    box_panel(ctx, "child", &p.child)
    parent, child := box_of(p.parent, -1), box_of(p.child, 1)
    mu.label(ctx, fmt.tprintf("room missing for %v: %.3f", size, mechjoint.joint_room(kind, size, parent, child)))
    mu.label(ctx, fmt.tprintf("room missing for S: %.3f", mechjoint.joint_room(kind, .S, parent, child)))
  }
}
