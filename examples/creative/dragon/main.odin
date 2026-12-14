// Dragon: a mech dragon bolted together from primitives on a mech.Rig, riding a loop (mech.track_pin),
// assembling out of its scattered pieces, drawn by mechdraw.Drawer. Ported from the mech playground on
// hucancode.com.
package main

import "core:fmt"
import "core:hash"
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
LAP_SECONDS :: 4
BUILD_SECONDS :: 6
STROKES :: 4
SWING :: 22 * DEG
BEND :: 20 * DEG
MAX_PIECES :: 4096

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

// Axis is what a bone turns about: its x or y by its angle, or FREE, placed by the track.
Axis :: enum u8 {
  X,
  Y,
  FREE,
}

@(rodata)
KINDS := [Axis]mech.Kind{.X = .PIN, .Y = .SPIN, .FREE = .FIXED}

Link :: struct {
  part:   PartKind,
  params: Params,
  parent: int,
  at:     Slot,
  joint:  Maybe(Joint),
  spine:  bool,
  sign:   f32,
  phase:  f32,
  mount:  SlotDef,
  first:  int,
  bone:   int,
  seat:   geometry.Transform,
}

// what a piece's colour is picked by: its unit and size, mixed with the seed
Key :: u32

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  loop:     geometry.Arc([3]f32),
  total:    f32,
  units:    map[Unit]int,
  links:    [dynamic]Link,
  // the link each group gathers, to set its normal once the link is seated
  grouped:  [dynamic]int,
  keys:     [dynamic]Key,
  rig:      mech.Rig,
  drawer:   mechdraw.Drawer,
  rest:     []mech.Mat,
  cursor:   struct {
    bone, group: int,
    seat: geometry.Transform,
  },
  build:    struct {
    t:       f32,
    playing: bool,
    // the frames when the build began: where the parts park, fixed in the world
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
  if !mechdraw.drawer_init(&app.drawer, r, MAX_PIECES) do return .FAIL

  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {24, 0.05, 24})
  mjolnir.spawn(&app.scene, r, render.light_create(r, render.make_point_light(color = {1, 0.95, 0.85}, intensity = 40, radius = 20)), {0, 4, 0})
  build(app)
  recolor(app)

  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 20, target = {0, 3, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  mech.rig_destroy(&app.rig)
  delete(app.rest)
  delete(app.build.begun)
  delete(app.units)
  delete(app.keys)
  delete(app.grouped)
  delete(app.links)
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
// every piece on its bone, or flying to it while it assembles.
place :: proc(app: ^App) {
  rig := app.rig
  values := make([]f32, rig.values, context.temp_allocator)
  pins := make([]mech.Mat, len(rig.frames), context.temp_allocator)
  world := make([]mech.Mat, len(rig.frames), context.temp_allocator)
  live := make([]mech.Mat, len(rig.pieces), context.temp_allocator)
  ride(app, app.pose, values, pins)
  mech.frames_world(rig, values, 1, world, pins)
  mech.pieces_world(rig, world, live)
  placed := live
  if app.build.t == 0 || len(app.build.begun) != len(world) {
    resize(&app.build.begun, len(world))
    copy(app.build.begun[:], world)
  }
  if app.build.t < 1 {
    placed = make([]mech.Mat, len(rig.pieces), context.temp_allocator)
    mech.assemble(rig, world, live, app.build.begun[:], app.build.t, mech.ASSEMBLY, placed)
  }
  mechdraw.drawer_add(&app.drawer, rig, placed)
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
      recolor(app)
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

// unit is the drawer's unit mesh of `unit`, made the first time.
unit :: proc(app: ^App, unit: Unit) -> int {
  if id, ok := app.units[unit]; ok do return id
  g: geometry.Mesh
  switch unit.kind {
  case .BOX:
    g = geometry.make_wedge(unit.param) if unit.param > 0 else geometry.make_cube()
  case .CYLINDER:
    g = geometry.make_cylinder(segments = 24, height = 1)
  case .HALF_CYLINDER:
    g = geometry.make_cylinder(segments = 16, height = 1, arc = math.PI)
  case .QUARTER_CYLINDER:
    g = geometry.make_cylinder(segments = 10, height = 1, arc = math.PI / 2)
  case .CONE:
    g = geometry.make_cone(segments = 24, height = 1, top_radius = unit.param)
  case .SPHERE:
    g = geometry.make_sphere()
  }
  id := mechdraw.drawer_unit(&app.drawer, &app.renderer, g)
  app.units[unit] = id
  return id
}

recolor :: proc(app: ^App) {
  for &p, i in app.rig.pieces {
    c := PALETTE[(app.keys[i] ~ app.seed) % len(PALETTE)]
    p.color = {c.r, c.g, c.b, 1}
  }
}

add :: proc(app: ^App, shape: Shape) {
  shape := shape
  c := &app.cursor
  for part in shape.parts[:shape.count] {
    scale := part.place.scale
    key := fmt.tprintf("%v %.4f %.4f %.4f %.4f", part.unit.kind, part.unit.param, scale.x, scale.y, scale.z)
    mech.rig_piece(&app.rig, c.bone, unit(app, part.unit), c.group, geometry.transform_mul(c.seat, part.place))
    append(&app.keys, hash.fnv32a(transmute([]u8)key))
  }
}

emit :: proc(app: ^App, bone: int, seat := geometry.TRANSFORM_IDENTITY) {
  app.cursor = {bone, len(app.rig.groups) - 1, seat}
}

group :: proc(app: ^App, link: int) {
  mech.rig_group(&app.rig, app.links[link].bone)
  append(&app.grouped, link)
}

bone :: proc(app: ^App, parent: int, offset: [3]f32, rest: quaternion128, axis: Axis) -> int {
  return mech.rig_frame(&app.rig, parent, KINDS[axis], {offset, rest, 1})
}

link :: proc(app: ^App, part: PartKind, parent: int, at: Slot, params: Maybe(Params) = nil, spine := false) -> int {
  append(&app.links, Link{part = part, params = params.? or_else PARAMS[part], parent = parent, at = at, spine = spine})
  return len(app.links) - 1
}

// limb hangs an arm (`arm`) or a leg off `parent`: its upper part, swinging by `sign`, and its
// lower one, both stepping at `phase`.
limb :: proc(app: ^App, arm: bool, parent: int, at: Slot, joint: Joint, sign, phase: f32) {
  up := link(app, .UPPER_ARM if arm else .THIGH, parent, at)
  low := link(app, .FOREARM if arm else .SHIN, up, .ELBOW if arm else .KNEE)
  app.links[up].joint = joint
  app.links[up].sign = sign
  app.links[up].phase, app.links[low].phase = phase, phase
}

build :: proc(app: ^App) {
  head := link(app, .HEAD, -1, .NECK)
  link(app, .JAW, head, .JAW)
  prev := link(app, .BODY_SEGMENT, head, .NECK, spine = true)
  shoulders, hips: int
  for i in 2 ..= 6 {
    prev = link(app, .BODY_SEGMENT, prev, .REAR, spine = true)
    if i == 2 do shoulders = prev
    if i == 5 do hips = prev
  }
  prev = link(app, .BODY_SEGMENT2, prev, .REAR, TAPER_START, true)
  for _ in 0 ..< 3 do prev = link(app, .BODY_SEGMENT2, prev, .REAR, spine = true)
  link(app, .TAIL, prev, .REAR, spine = true)
  limb(app, true, shoulders, .FLANK_L, SHOULDER, 1, 0)
  limb(app, true, shoulders, .FLANK_R, SHOULDER, -1, 0.5)
  limb(app, false, hips, .FLANK_L, HIP, 1, 0.5)
  limb(app, false, hips, .FLANK_R, HIP, -1, 0)

  for &l, i in app.links {
    l.mount = slots(l.part, l.params)[.MOUNT].? or_else {}
    l.first = len(app.rig.frames)
    if l.parent < 0 {
      l.mount = slots(l.part, l.params)[l.at].?
      l.first = bone(app, -1, {}, linalg.QUATERNIONF32_IDENTITY, .FREE)
      l.bone = l.first
      l.seat = {-l.mount.face.position, linalg.QUATERNIONF32_IDENTITY, 1}
    } else {
      parent := &app.links[l.parent]
      slot := slots(parent.part, parent.params)[l.at].?
      j := l.joint.? or_else slot.joint.?
      a, b := mounts(j)
      joined := geometry.seat(slot.face, a)
      if slot.axis do joined.position = slot.face.position
      joined = geometry.transform_mul(parent.seat, joined)
      origin, r := joined.position, joined.rotation
      group(app, i)
      switch j.kind {
      case .HINGE, .BALL:
        hinge := j.kind == .HINGE
        l.first = bone(app, parent.bone, origin, r, .X if hinge else .FREE)
        l.bone = l.first
        emit(app, parent.bone, joined)
        if hinge do hinge_female(app, j, false)
        else do ball_female(app, j)
        emit(app, l.first)
        if hinge do hinge_male(app, j, false, false)
        else do ball_male(app, j)
      case .DISC_HINGE:
        // a turntable, then a hinge on it
        l.first = bone(app, parent.bone, origin, r, .Y)
        l.bone = bone(app, l.first, {}, linalg.quaternion_angle_axis(HPI, X), .X)
        emit(app, l.first)
        hinge_female(app, j, true)
        emit(app, l.bone)
        hinge_male(app, j, true, true)
      }
      l.seat = geometry.seat(b, l.mount.face)
      if l.mount.axis do l.seat.position = -linalg.mul(l.seat.rotation, l.mount.face.position)
    }
    group(app, i)
    emit(app, l.bone, l.seat)
    build_part(app, l.part, l.params)
  }
  for l, g in app.grouped {
    link := app.links[l]
    app.rig.groups[g].normal = -linalg.normalize(linalg.mul(link.seat.rotation, link.mount.face.normal))
  }
  app.rest = make([]mech.Mat, len(app.rig.frames))
  mech.frames_world(app.rig, make([]f32, app.rig.values, context.temp_allocator), 1, app.rest)
}

// ride poses the dragon at loop offset `pose.offset` into `values` and `pins`: its head and spine
// riding the loop, its limbs striding and its jaw open by the pose.
ride :: proc(app: ^App, pose: Pose, values: []f32, pins: []mech.Mat) {
  spine := make([dynamic]int, 0, 16, context.temp_allocator)
  for l in app.links do if l.parent < 0 || l.spine do append(&spine, l.first)
  head := (pose.offset - math.floor(pose.offset)) * app.total
  mech.track_pin(app.rig, app.rest, spine[:], app.loop, head, 1, {0, 1, 0}, {}, 0, pins)
  for l in app.links {
    phase := (pose.offset * STROKES + l.phase) * 2 * math.PI
    angle: f32
    #partial switch l.part {
    case .JAW:
      angle = pose.jaw
    case .UPPER_ARM:
      angle = l.sign * (pose.arm_swing + SWING * math.sin(phase))
    case .THIGH:
      angle = l.sign * (pose.leg_swing + SWING * math.sin(phase))
    case .FOREARM:
      angle = pose.elbow + BEND * math.sin(phase - HPI)
    case .SHIN:
      angle = pose.knee + BEND * math.sin(phase - HPI)
    case:
      continue
    }
    values[app.rig.frames[l.first].first] = angle
  }
}
