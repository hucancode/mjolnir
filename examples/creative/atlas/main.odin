// Atlas: a robot built from hinges and ball joints, driven by channels. Watch it dance, pose it, or
// watch it assemble out of its scattered pieces. Its pieces are drawn at once by mechdraw.Drawer.
// Its feet stand on the floor by mjolnir's leg and foot IK (animation.leg_measure, foot_measure,
// foot_solve): the dance only says where each sole goes, and the foot lands on its heel, stands
// flat, peels its heel up and rolls over its hinged toes, which follow it through (LagHistory).
package main

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:strings"
import mu "vendor:microui"
import "mjolnir"
import "mjolnir/animation"
import "mjolnir/debugui"
import "mjolnir/geometry"
import "mjolnir/input"
import "mjolnir/mech"
import "mjolnir/mechdraw"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

DEG :: math.PI / 180

Side :: enum u8 {
  L,
  R,
}

Channel :: enum u8 {
  HIP_LEVEL,
  HEAD_YAW,
  HEAD_PITCH,
  TWIST,
  WAIST_BEND,
  WAIST_TILT,
  SHOULDER,
  ARM_OUT,
  ARM_TWIST,
  ELBOW,
  FORE_TWIST,
  WRIST_BEND,
  WRIST_TILT,
  WRIST_TWIST,
  CURL,
  HIP,
  KNEE,
  ANKLE,
  CURL_BASE,
  CURL_MID,
  CURL_TIP,
}

RIGHT :: len(Channel) - int(Channel.SHOULDER)
CHANNEL_COUNT :: len(Channel) + RIGHT
Pose :: [CHANNEL_COUNT]f32
MAX_JOINT_SPEED :: 3.5
BUILD_SECONDS :: 6
// how far the robot's pieces fly to assemble, against the dragon's
ROBOT_REACH :: 0.3
MAX_PIECES :: 2048

Tier :: enum u8 {
  CORE,
  LIMB,
  TIP,
}

Control :: struct {
  name:       string,
  min, max:   f32,
  big, ratio: bool,
  tier:       Tier,
}

CONTROLS := [Channel]Control {
  .HIP_LEVEL   = {"hip level", -1.5, 0, true, true, .CORE},
  .HEAD_YAW    = {"head yaw", -math.PI, math.PI, true, false, .TIP},
  .HEAD_PITCH  = {"head pitch", -30 * DEG, 30 * DEG, true, false, .TIP},
  .TWIST       = {"waist twist", -math.PI, math.PI, true, false, .CORE},
  .WAIST_BEND  = {"waist bend", -45 * DEG, 45 * DEG, true, false, .CORE},
  .WAIST_TILT  = {"waist tilt", -45 * DEG, 45 * DEG, true, false, .CORE},
  .SHOULDER    = {"arm swing", -math.PI, math.PI, true, false, .LIMB},
  .ARM_OUT     = {"arm raise", -10 * DEG, math.PI, true, false, .LIMB},
  .ARM_TWIST   = {"arm twist", -math.PI, math.PI, true, false, .LIMB},
  .ELBOW       = {"elbow bend", -math.PI / 2, math.PI / 2, false, false, .LIMB},
  .FORE_TWIST  = {"forearm twist", -math.PI, math.PI, false, false, .LIMB},
  .WRIST_BEND  = {"wrist bend", -100 * DEG, 100 * DEG, false, false, .TIP},
  .WRIST_TILT  = {"wrist tilt", -100 * DEG, 100 * DEG, false, false, .TIP},
  .WRIST_TWIST = {"wrist twist", -math.PI, math.PI, false, false, .TIP},
  .CURL        = {"finger curl", 0, 1, false, true, .TIP},
  .HIP         = {"leg swing", -45 * DEG, 45 * DEG, true, false, .CORE},
  .KNEE        = {"knee bend", -math.PI / 3, 0, true, false, .LIMB},
  .ANKLE       = {"ankle bend", -30 * DEG, 30 * DEG, false, false, .TIP},
  .CURL_BASE   = {},
  .CURL_MID    = {},
  .CURL_TIP    = {},
}

HOME := Pose {
  int(Channel.ARM_OUT)            = math.PI / 6,
  int(Channel.ARM_OUT) + RIGHT    = math.PI / 6,
  int(Channel.ELBOW)              = math.PI / 3,
  int(Channel.ELBOW) + RIGHT      = math.PI / 3,
  int(Channel.WRIST_TILT)         = math.PI / 6,
  int(Channel.WRIST_TILT) + RIGHT = math.PI / 6,
  int(Channel.CURL)               = 0.35,
  int(Channel.CURL) + RIGHT       = 0.35,
}

CURL_RANGES := [3]struct {
  from, to: [2]f32,
} {
  {{0, 0.5}, {0, -math.PI / 6}},
  {{0.2, 0.8}, {0, math.PI / 4}},
  {{0.5, 1}, {0, math.PI / 4}},
}

PALETTE := [?][4]f32 {
  {0.65, 0.12, 0.14, 1},
  {0.95, 0.45, 0.15, 1},
  {0.98, 0.82, 0.25, 1},
  {0.75, 0.88, 0.35, 1},
  {0.2, 0.55, 0.25, 1},
  {0.1, 0.35, 0.3, 1},
  {0.3, 0.8, 0.75, 1},
  {0.55, 0.82, 0.95, 1},
  {0.15, 0.35, 0.7, 1},
  {0.12, 0.15, 0.4, 1},
  {0.45, 0.25, 0.65, 1},
  {0.85, 0.55, 0.9, 1},
  {0.92, 0.3, 0.55, 1},
  {0.96, 0.94, 0.88, 1},
  {0.5, 0.55, 0.6, 1},
  {0.12, 0.14, 0.17, 1},
}

Drive :: struct {
  joint:   string,
  follows: []Channel,
}

DRIVES := [?]Drive {
  {"torso.waist", {.WAIST_BEND, .TWIST, .WAIST_TILT}},
  {"head.neck", {.HEAD_PITCH, .HEAD_YAW}},
  {"arm.shoulder", {.SHOULDER, .ARM_OUT, .ARM_TWIST}},
  {"fore.elbow", {.ELBOW}},
  {"fore.twist", {.FORE_TWIST}},
  {"palm.wrist", {.WRIST_BEND, .WRIST_TILT}},
  {"palm.twist", {.WRIST_TWIST}},
  {"thumb_1.curl", {.CURL_BASE}},
  {"thumb_2.curl", {.CURL_MID}},
  {"thumb_3.curl", {.CURL_TIP}},
  {"index_1.curl", {.CURL_BASE}},
  {"index_2.curl", {.CURL_MID}},
  {"index_3.curl", {.CURL_TIP}},
  {"ring_1.curl", {.CURL_BASE}},
  {"ring_2.curl", {.CURL_MID}},
  {"ring_3.curl", {.CURL_TIP}},
  {"thigh.hip", {.HIP}},
  {"shin.knee", {.KNEE}},
  {"foot.ankle", {.ANKLE}},
}

Leg :: struct {
  hip, knee, ankle: int,
}

// Foot is a leg standing by IK: its chain (the hip's three frames, the knee, the ankle: the foot's own
// joint), its sole in the ankle bone's frame, its toe bone, what leg_measure and foot_measure read
// off it at rest, and where its sole was, for its toes to follow.
Foot :: struct {
  chain:   [5]u32,
  sole:    [3]f32,
  toe:     int,
  leg:     animation.LegRig,
  foot:    animation.FootRig,
  history: animation.LagHistory,
}

// FOOT_TRAIL is how a foot's ball and toes follow its sole: each link where it was over the
// tenth of a second before the last's.
FOOT_TRAIL :: animation.Lag{step = 0.08, window = 0.08, samples = 4}

// the corners of make_cube's box, in its frame
CUBE_CORNERS :: [8][3]f32{{-1, -1, -1}, {1, -1, -1}, {-1, 1, -1}, {1, 1, -1}, {-1, -1, 1}, {1, -1, 1}, {-1, 1, 1}, {1, 1, 1}}

Orb :: struct {
  node:                 world.NodeHandle,
  radius, height, tilt: f32,
  speed, phase:         f32,
}

ORB_COLORS := [?][3]f32{{1, 0.35, 0.4}, {1, 0.65, 0.3}, {0.45, 1, 0.55}, {0.35, 0.75, 1}, {0.75, 0.45, 1}}
ORB_SIZE :: 0.1

App :: struct {
  platform:  platform.Platform,
  scene:     world.World,
  renderer:  render.Renderer,
  input:     input.State,
  debug:     debugui.Context,
  orbit:     render.Orbit,
  // the pieces on the bones, drawn at once, coloured by their primitive and the seed
  body:      mech.Body,
  drawer:    mechdraw.Drawer,
  units:     []i32,
  bound:     [dynamic]int, // the channel each value of the body follows, -1 none
  build:     struct {
    t:       f32,
    playing: bool,
    // the bones when the build began: where the parts park, fixed in the world
    begun:   [dynamic]mech.Mat,
  },
  seed:      u32,
  leg:       Leg, // the left one: both are alike
  rig:       animation.Pose, // the body's frames as mjolnir's animation sees them, posed by the channels then IK
  feet:      [Side]Foot,
  foot_ik:   bool,
  bone_corners: [Side][dynamic]animation.BoneCorner,
  corners:   [dynamic][3]f32, // foot_measure's
  conforms:  [dynamic]animation.FootConform,
  thigh:     f32,
  shin:      f32,
  root_y:    f32,
  pose:      Pose,
  current:   Pose,
  choreo:    Choreo,
  dancing:   bool,
  tempo:     f32,
  orbs:      [len(ORB_COLORS)]Orb,
  time:      f32,
}

chan :: proc(c: Channel, side := Side.L) -> int {
  return int(c) if c < .SHOULDER || side == .L else int(c) + RIGHT
}

channel_of :: proc(key: int) -> (Channel, Side) {
  if key < len(Channel) do return Channel(key), .L
  return Channel(key - RIGHT), .R
}

is_limb :: proc(c: Channel) -> bool {
  return c >= .SHOULDER
}

LEG :: [3]Channel{.HIP, .KNEE, .ANKLE}

is_leg :: proc(c: Channel) -> bool {
  for l in LEG do if c == l do return true
  return false
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  app.pose = HOME
  app.current = HOME
  app.dancing = true
  app.foot_ik = true
  app.build.playing = true
  app.tempo = 60 / PERIOD
  app.seed = rand.uint32()
  if !platform.init(&app.platform, 1280, 720, "Atlas") do return
  if !render.init(&app.renderer, app.platform.window) do return
  if !world.init(&app.scene) do return
  choreo_init(&app.choreo, rand.uint32(), true)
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

  mjolnir.spawn(&app.scene, r, render.primitive(r, .CUBE, .GRAY), {0, -0.05, 0}, scale = {20, 0.05, 20})

  if !mechdraw.drawer_init(&app.drawer, r, MAX_PIECES) do return .FAIL
  if !build(app) do return .FAIL
  app.units = make([]i32, len(app.body.units))
  for u, i in app.body.units do app.units[i] = i32(mechdraw.drawer_unit(&app.drawer, r, mech.unit_mesh(u.unit, u.param, false)))
  stand(app)
  orb_sphere := render.mesh_create(r, geometry.make_sphere())
  for color, i in ORB_COLORS {
    light, ok := render.light_create(r, render.make_point_light(color, 30, 12))
    if !ok do continue
    f := f32(i)
    orb := &app.orbs[i]
    orb^ = {
      radius = 2.4 + 0.3 * f,
      height = 1 + 0.9 * f,
      tilt   = 0.5 * math.sin(f * 2.1),
      speed  = (0.6 + 0.2 * f) * (1 if i % 2 == 0 else -1),
      phase  = f * math.TAU / len(ORB_COLORS),
    }
    orb.node = mjolnir.spawn(&app.scene, r, light, orb_position(orb^, 0))
    material := render.material_create(r, render.make_material(base_color_factor = {color.r, color.g, color.b, 1}, emissive_factor = 5))
    mjolnir.spawn(&app.scene, r, render.MeshAttachment{mesh = orb_sphere, material = material, no_shadow = true}, scale = ORB_SIZE, parent = orb.node)
  }

  app.orbit = {yaw = 0.7, pitch = 0.25, distance = 7, target = {0, 2.6, 0}}
  return .READY
}

shutdown :: proc(app: ^App) {
  mechdraw.drawer_destroy(&app.drawer, &app.renderer)
  mech.body_destroy(&app.body)
  delete(app.units)
  delete(app.bound)
  delete(app.build.begun)
  for &f in app.feet do animation.lag_history_destroy(&f.history)
  for c in app.bone_corners do delete(c)
  delete(app.corners)
  delete(app.conforms)
  mech.pose_destroy(&app.rig)
  choreo_destroy(&app.choreo)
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
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)

  if app.dancing do choreo_step(&app.choreo, dt * app.tempo * PERIOD / 60, &app.pose)
  step := MAX_JOINT_SPEED * dt
  for &v, i in app.current do v += clamp(app.pose[i] - v, -step, step)
  if app.build.playing do app.build.t = min(1, app.build.t + dt / BUILD_SECONDS)
  app.build.playing &= app.build.t < 1
  pose(app)
  show(app)
  app.time += dt
  for orb in app.orbs do world.transform(&app.scene, orb.node).position = orb_position(orb, app.time)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

orb_position :: proc(o: Orb, t: f32) -> [3]f32 {
  a := o.phase + o.speed * t
  return {o.radius * math.cos(a), o.height + o.radius * o.tilt * math.sin(a), o.radius * math.sin(a)}
}

pose :: proc(app: ^App) {
  solved := app.current
  drop := hip_drop(app, solved[Channel.HIP_LEVEL])
  for side in Side {
    curl := solved[chan(.CURL, side)]
    for c, i in CURL_RANGES {
      t := clamp((curl - c.from[0]) / (c.from[1] - c.from[0]), 0, 1)
      solved[chan(Channel(int(Channel.CURL_BASE) + i), side)] = math.lerp(c.to[0], c.to[1], t)
    }
  }
  solve(app, solved[:], {0, app.root_y - drop, 0})
  if app.foot_ik do for side in Side do stand_on(app, side)
}

// show draws the pieces on the bones as solved, or flying to them while the robot assembles.
show :: proc(app: ^App) {
  body := app.body.rig
  bones := make([]mech.Mat, len(body.frames), context.temp_allocator)
  for &m, i in bones do m = linalg.matrix4_from_trs_f32(app.rig.positions[i], app.rig.rotations[i], 1)
  live := make([]mech.Mat, len(body.pieces), context.temp_allocator)
  mech.pieces_world(body, bones, live)
  placed := live
  if app.build.t == 0 || len(app.build.begun) != len(bones) {
    resize(&app.build.begun, len(bones))
    copy(app.build.begun[:], bones)
  }
  if app.build.t < 1 {
    placed = make([]mech.Mat, len(body.pieces), context.temp_allocator)
    flight := mech.ASSEMBLY
    flight.reach = ROBOT_REACH
    mech.assemble(body, bones, live, app.build.begun[:], app.build.t, flight, placed)
  }
  mechdraw.drawer_add(&app.drawer, body, placed, PALETTE[:], seed = app.seed, units = app.units)
  mechdraw.drawer_stage(&app.drawer, &app.renderer)
}


// stand_on puts foot `side`'s sole where the channels put it, but never below the floor (y = 0),
// by mjolnir's leg and foot IK: the leg reaches it, the foot lands heel first, stands flat, peels
// its heel up as the leg runs out of reach and rolls over its toes, which follow it.
stand_on :: proc(app: ^App, side: Side) {
  f := &app.feet[side]
  p := app.rig
  chain := f.chain[:]
  ankle := chain[len(chain) - 1]
  target := p.positions[ankle] + linalg.mul(p.rotations[ankle], f.sole)
  target.y = max(target.y, 0)
  animation.lag_record(&f.history, app.time, target[:])
  trail: [2][3]f32
  for &t, link in trail {
    animation.lag_read(&f.history, FOOT_TRAIL, link, app.time, t[:])
    t -= target
  }
  toes := animation.foot_solve(p, chain, f.leg, f.foot, app.corners[:], app.conforms[:], target, trail[0], trail[1])
  moved := make([]bool, len(p.parents), context.temp_allocator)
  for b in chain do moved[b] = true
  animation.pose_propagate(p, moved)
  animation.foot_conform(p, f.foot, app.corners[:], app.conforms[:], toes)
}

hip_drop :: proc(app: ^App, level: f32) -> f32 {
  t, s := app.thigh, app.shin
  per_level := t + s - math.sqrt(t * t + s * s + 2 * t * s * math.cos(CONTROLS[.KNEE].min))
  return clamp(-min(level, 0) * per_level, 0, t + s - abs(t - s) - 0.02)
}

stand :: proc(app: ^App) {
  app.rig = mech.rig_pose(app.body.rig)
  rest: Pose
  solve(app, rest[:])
  leg := app.leg
  hip, knee, ankle := app.rig.positions[leg.hip], app.rig.positions[leg.knee], app.rig.positions[leg.ankle]
  app.thigh, app.shin = linalg.length(hip - knee), linalg.length(knee - ankle)
  sole := app.feet[.L].sole
  app.root_y = -(ankle.y + linalg.mul(app.rig.rotations[leg.ankle], sole).y)
  // standing on the floor at rest, each leg read for IK: how it bends, its foot's corners
  solve(app, rest[:], {0, app.root_y, 0})
  for side in Side {
    f := &app.feet[side]
    f.leg = animation.leg_measure(app.rig, f.chain[:], f.sole, ends = 1)
    f.foot = animation.foot_measure(app.rig, f.chain[:], f.leg, app.bone_corners[side][:], &app.corners, &app.conforms)
    f.history = animation.lag_history_make(32, 3)
  }
}

panel :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  if debugui.window(&app.debug, "Settings", {20, 20, 290, 270}) {
    mu.layout_row(ctx, {90, -1}, 0)
    mu.checkbox(ctx, "Dance", &app.dancing)
    mu.checkbox(ctx, "Foot IK", &app.foot_ik)
    if .CHANGE in mu.checkbox(ctx, "Mirror", &app.choreo.mirror) do choreo_rewire(&app.choreo)
    mu.layout_row(ctx, {-1}, 0)
    if .SUBMIT in mu.button(ctx, "New colors") do app.seed = rand.uint32()
    mu.layout_row(ctx, {110, -1}, 0)
    if .SUBMIT in mu.button(ctx, "Assemble") do app.build.t, app.build.playing = 0, true
    if .CHANGE in mu.slider(ctx, &app.build.t, 0, 1, 0, "%.2f") do app.build.playing = false
    mu.label(ctx, "tempo")
    mu.slider(ctx, &app.tempo, 20, 160, 1, "%.0f bpm")
    mu.label(ctx, "antic")
    mu.slider(ctx, &app.choreo.weights[.ANTIC], 0.05, 1, 0, "%.2f")
    mu.label(ctx, "move")
    mu.slider(ctx, &app.choreo.weights[.MOVE], 0.05, 1, 0, "%.2f")
    mu.label(ctx, "bounce")
    mu.slider(ctx, &app.choreo.weights[.BOUNCE], 0, 0.5, 0, "%.2f")
    mu.label(ctx, "rest")
    mu.slider(ctx, &app.choreo.weights[.REST], 0, 1, 0, "%.2f")
    mu.label(ctx, "bounce power")
    mu.slider(ctx, &app.choreo.power, 0, 0.5, 0, "%.2f")
  }
  if debugui.window(&app.debug, "Rig", {970, 20, 290, 430}, {.RIGHT, .TOP}) {
    for c in Channel {
      ctl := CONTROLS[c]
      if ctl.max <= ctl.min do continue
      if is_limb(c) do mu.layout_row(ctx, {110, 75, -1}, 0)
      else do mu.layout_row(ctx, {110, -1}, 0)
      mu.label(ctx, ctl.name)
      scale: f32 = 1 if ctl.ratio else DEG
      for side in Side {
        if side == .R && !is_limb(c) do continue
        key := chan(c, side)
        value := app.pose[key] / scale
        mu.push_id(ctx, uintptr(key))
        changed := .CHANGE in mu.slider(ctx, &value, ctl.min / scale, ctl.max / scale, 0 if ctl.ratio else 1, "%.2f" if ctl.ratio else "%.0f")
        mu.pop_id(ctx)
        if !changed do continue
        app.pose[key] = value * scale
        if is_limb(c) && app.choreo.mirror do app.pose[chan(c, .R if side == .L else .L)] = app.pose[key]
      }
    }
  }
}

// solve poses the frames by `channels`, the root at `origin`: app.rig, for IK to edit and the scene to show.
solve :: proc(app: ^App, channels: []f32, origin: [3]f32 = {}) {
  values := make([]f32, app.body.rig.values, context.temp_allocator)
  for c, v in app.bound do if c >= 0 do values[v] = channels[c]
  mech.pose_turn(app.body.rig, app.rig, values, origin)
}

build :: proc(app: ^App) -> bool {
  model, loaded := mech.model_load(#load("assets/atlas.mech"), context.temp_allocator)
  if !loaded do return false
  app.body = mech.model_build(model)
  app.bound = make([dynamic]int, app.body.rig.values)
  for &c in app.bound do c = -1
  for ch in app.body.channels {
    side, joint := Side.L, ch.name
    if strings.has_prefix(joint, "r_") do side = .R
    if strings.has_prefix(joint, "l_") || strings.has_prefix(joint, "r_") do joint = joint[2:]
    for d in DRIVES do if d.joint == joint do for c, k in d.follows do app.bound[ch.first + k] = chan(c, side)
  }
  for side in Side do feet_read(app, side)
  return true
}

feet_read :: proc(app: ^App, side: Side) {
  prefix := "l_" if side == .L else "r_"
  named :: proc(app: ^App, prefix, name: string) -> u32 {
    i, _ := mech.frame_index(app.body, strings.concatenate({prefix, name}, context.temp_allocator))
    return u32(i)
  }
  f := &app.feet[side]
  f.chain = {named(app, prefix, "thigh.hip#0"), named(app, prefix, "thigh.hip#1"), named(app, prefix, "thigh.hip#2"), named(app, prefix, "shin.knee"), named(app, prefix, "foot.ankle")}
  f.toe = int(named(app, prefix, "toe.hinge"))
  f.sole = app.body.legs[int(side)].sole
  if side == .L do app.leg = {int(f.chain[1]), int(f.chain[3]), int(f.chain[4])}
  for part in app.body.shapes {
    if part.name != strings.concatenate({prefix, "foot"}, context.temp_allocator) && part.name != strings.concatenate({prefix, "toe"}, context.temp_allocator) do continue
    for p in app.body.rig.pieces[part.first:][:part.count] {
      u := app.body.units[p.unit].unit
      if u != .BOX && u != .WEDGE do continue
      for c in CUBE_CORNERS do append(&app.bone_corners[side], animation.BoneCorner{u32(p.frame), (p.local * [4]f32{c.x, c.y, c.z, 1}).xyz})
    }
  }
}
