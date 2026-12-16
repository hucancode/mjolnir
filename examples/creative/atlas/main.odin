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
X :: [3]f32{1, 0, 0}
Y :: [3]f32{0, 1, 0}
Z :: [3]f32{0, 0, 1}
NEG_X :: [3]f32{-1, 0, 0}
NEG_Y :: [3]f32{0, -1, 0}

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

HEAD_R :: 0.28
HEAD_D :: 0.56
INNER_R :: 0.24
CHEST_W :: 1.15
CHEST_H :: 0.95
CHEST_D :: 0.68
TAPER_H :: 0.13
CHEST_Y :: TAPER_H - 0.04
CHEST_TOP :: CHEST_Y + CHEST_H
FLANK_R :: CHEST_D / 2
NECK_Y :: CHEST_TOP + 0.1
SHOULDER_Y :: CHEST_TOP - 0.3
HIP_W :: 0.72
HIP_H :: 0.25
DISC_T :: 0.14
DOME_W :: HIP_W * 0.6
HIP_Y :: -0.14 - HIP_H * 0.45
WAIST_GIRTH :: 0.44
NECK_GIRTH :: 0.34
LOOSE :: Bind{channel = -1, sign = 1}
// LOCKED is an axis nothing turns: stops a hair apart, for equal ones leave a joint free
LOCKED :: Bind{channel = -1, sign = 1, lo = -0.001, hi = 0.001}
TOE_HINGE :: Bind{channel = -1, sign = 1, lo = -40 * DEG, hi = 40 * DEG}
THUMB := linalg.quaternion_angle_axis_f32(math.PI, {0, 1, 0})
ARM_LEN :: 0.5
ARM_W :: 0.3
FORE_LEN :: 0.45
FORE_W :: 0.26
PALM_W :: 0.26
PALM_H :: 0.26
PALM_D :: 0.24
DIGIT_LEN :: 0.12
DIGIT_W :: 0.1
THIGH_LEN :: 0.56
THIGH_W :: 0.38
SHIN_LEN :: 0.6
SHIN_W :: 0.32
FOOT_LEN :: 0.62
FOOT_W :: 0.32
HEEL_D :: 0.14
HEEL_CAP_D :: 0.14
FOOT_H :: 0.2
TOE_D :: 0.2
ANKLE_D :: 0.24
SOLE_Y :: -0.02
// MECHANICAL is how far a leg's joints may turn when the pose asks for more than the sliders' range: a crouch
// folds the knee deep, the hip and ankle following.
MECHANICAL := #partial [Channel]f32 {
  .HIP   = 100 * DEG,
  .KNEE  = 150 * DEG,
  .ANKLE = 80 * DEG,
}

// Bind is what a joint's value follows: a channel (-1 none), the turn it takes per unit of it, and its stops.
Bind :: struct {
  channel: int,
  sign:    f32,
  lo, hi:  f32,
}

// Link is one mechanism of a joint, its values bound to channels.
Link :: struct {
  kind:  mech.JointKind,
  binds: [3]Bind,
}

Frame :: mech.Mount

Mesh :: enum {
  BOX,
  CYLINDER,
  HALF_CYLINDER,
  SPHERE,
  FOOT_SLOPE,
  HEEL_SLOPE,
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
  body:      mech.Rig,
  drawer:    mechdraw.Drawer,
  units:     [Mesh]int,
  bound:     [dynamic]int, // the channel each value of the body follows, -1 none
  build:     struct {
    t:       f32,
    playing: bool,
    // the bones when the build began: where the parts park, fixed in the world
    begun:   [dynamic]mech.Mat,
  },
  group:     int, // the part being built
  first:     int, // the first frame of the joints it hangs on
  seed:      u32,
  leg:       Leg, // the left one: both are alike
  rig:       animation.Pose, // the body's frames as mjolnir's animation sees them, posed by the channels then IK
  feet:      [Side]Foot,
  foot_ik:   bool,
  collect:   Maybe(Side), // building a foot: its pieces' corners go to bone_corners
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
  app.body.units = mechdraw.drawer_hardware(&app.drawer, r)
  app.units[.BOX], app.units[.CYLINDER], app.units[.SPHERE] = app.body.units.box, app.body.units.cylinder, app.body.units.sphere
  app.units[.HALF_CYLINDER] = mechdraw.drawer_unit(&app.drawer, r, geometry.make_cylinder(segments = 16, height = 1, arc = math.PI))
  app.units[.FOOT_SLOPE] = mechdraw.drawer_unit(&app.drawer, r, geometry.make_wedge(0.55))
  app.units[.HEEL_SLOPE] = mechdraw.drawer_unit(&app.drawer, r, geometry.make_wedge(0.7))
  build(app)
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
  mech.rig_destroy(&app.body)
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
  body := app.body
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
  mechdraw.drawer_add(&app.drawer, body, placed, PALETTE[:], seed = app.seed)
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
  app.rig = mech.rig_pose(app.body)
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

piece :: proc(app: ^App, f: Frame, mesh: Mesh, scale: [3]f32, position: [3]f32 = {}, rotation := linalg.QUATERNIONF32_IDENTITY) {
  placed := geometry.transform_mul(f.place, {position, rotation, scale})
  if side, ok := app.collect.?; ok && (mesh == .BOX || mesh == .FOOT_SLOPE || mesh == .HEEL_SLOPE) {
    for c in CUBE_CORNERS do append(&app.bone_corners[side], animation.BoneCorner{u32(f.bone), geometry.transform_point(placed, c)})
  }
  mech.rig_piece(&app.body, f.bone, app.units[mesh], app.group, placed)
}

box :: proc(app: ^App, f: Frame, size, position: [3]f32, rotation := linalg.QUATERNIONF32_IDENTITY, mesh := Mesh.BOX) {
  piece(app, f, mesh, size / 2, position, rotation)
}

cylinder :: proc(app: ^App, f: Frame, radius, height: f32, position: [3]f32 = {}, rotation := linalg.QUATERNIONF32_IDENTITY, mesh := Mesh.CYLINDER) {
  center := position + linalg.mul(rotation, [3]f32{0, height / 2, 0})
  piece(app, f, mesh, {radius, height, radius}, center, rotation)
}

// solve poses the frames by `channels`, the root at `origin`: app.rig, for IK to edit and the scene to show.
solve :: proc(app: ^App, channels: []f32, origin: [3]f32 = {}) {
  values := make([]f32, app.body.values, context.temp_allocator)
  for c, v in app.bound do if c >= 0 do values[v] = channels[c]
  mech.pose_turn(app.body, app.rig, values, origin)
}

// stops is the range a channel's joint turns through: the sliders', the legs' past it.
stops :: proc(c: Channel) -> (lo, hi: f32) {
  ctl, most := CONTROLS[c], MECHANICAL[c]
  lo = -most if ctl.min < 0 && most > 0 else ctl.min
  hi = most if ctl.max > 0 && most > 0 else ctl.max
  return
}

bind :: proc(c: Channel, side: Side, sign: f32) -> Bind {
  lo, hi := stops(c)
  return {chan(c, side), sign, lo, hi}
}

// joint bolts the mechanisms `links` one on the next to `slot` of `parent`, and starts the part hanging on them,
// standing at rest as `facing`: upright and to the front.
joint :: proc(app: ^App, parent: Frame, slot: geometry.Face, girth: f32, links: []Link, facing := linalg.QUATERNIONF32_IDENTITY) -> Frame {
  joints := make([]mech.Joint, len(links), context.temp_allocator)
  for l, i in links {
    joints[i] = {kind = l.kind, size = girth}
    for v in 0 ..< mech.JOINT_VALUES[l.kind] {
      b := l.binds[v]
      joints[i].min[v], joints[i].max[v], joints[i].flip[v] = b.lo, b.hi, b.sign < 0
      append(&app.bound, b.channel)
    }
  }
  builder, out, first := mech.joint_part(&app.body, parent, slot, joints, facing)
  app.group, app.first = builder.group, first
  return out
}

build :: proc(app: ^App) {
  pelvis := Frame{mech.rig_frame(&app.body, -1, .FIXED), geometry.TRANSFORM_IDENTITY}
  app.group = mech.rig_group(&app.body, pelvis.bone)
  cylinder(app, pelvis, HIP_W / 2, DISC_T, {0, -DISC_T, 0})
  cylinder(app, pelvis, HIP_H, DOME_W, {-DOME_W / 2, -DISC_T, 0}, linalg.quaternion_angle_axis(math.PI / 2, Y) * linalg.quaternion_angle_axis(math.PI / 2, X), .HALF_CYLINDER)

  torso := joint(app, pelvis, {{}, Y, Z}, WAIST_GIRTH, {{.BALL, {bind(.WAIST_BEND, .L, 1), bind(.TWIST, .L, 1), bind(.WAIST_TILT, .L, 1)}}})
  cw: f32 = CHEST_W - 2 * FLANK_R
  box(app, torso, {CHEST_W * 0.55, TAPER_H + 0.06, CHEST_D * 0.75}, {0, TAPER_H / 2, 0})
  box(app, torso, {cw, CHEST_H, 2 * FLANK_R}, {0, CHEST_Y + CHEST_H / 2, 0})
  for s in ([2]f32{1, -1}) do cylinder(app, torso, FLANK_R, CHEST_H - 0.002, {s * cw / 2, CHEST_Y + 0.001, 0}, linalg.quaternion_angle_axis(s * math.PI / 2, Y), .HALF_CYLINDER)
  box(app, torso, {cw * 0.85, CHEST_H * 0.72, 0.06}, {0, CHEST_Y + CHEST_H * 0.56, FLANK_R + 0.01})
  cylinder(app, torso, 0.17, 0.1, {0, CHEST_TOP, 0})

  head := joint(app, torso, {{0, NECK_Y, 0}, Y, Z}, NECK_GIRTH, {{.BALL, {bind(.HEAD_PITCH, .L, 1), bind(.HEAD_YAW, .L, 1), LOOSE}}})
  cy: f32 = HEAD_R + 0.04
  cylinder(app, head, 0.14, 0.05)
  cylinder(app, head, HEAD_R, HEAD_D, {0, cy, -HEAD_D / 2}, linalg.quaternion_angle_axis(math.PI / 2, X))
  cylinder(app, head, HEAD_R + 0.03, 0.06, {0, cy, HEAD_D / 2}, linalg.quaternion_angle_axis(math.PI / 2, X))
  cylinder(app, head, INNER_R, 0.05, {0, cy, HEAD_D / 2 + 0.06}, linalg.quaternion_angle_axis(math.PI / 2, X))
  for s in ([2]f32{1, -1}) do cylinder(app, head, 0.09, 0.06, {s * (HEAD_R + 0.06), cy, 0}, linalg.quaternion_angle_axis(s * math.PI / 2, Z))

  for side in Side do limbs(app, pelvis, torso, side)
}

limbs :: proc(app: ^App, pelvis, torso: Frame, side: Side) {
  sgn: f32 = 1 if side == .L else -1
  outward := linalg.quaternion_angle_axis(0 if side == .L else math.PI, Y)

  arm := joint(app, torso, {{-sgn * CHEST_W / 2, SHOULDER_Y, 0}, -sgn * X, sgn * Z}, 1.35 * ARM_W, {{.DISC, {bind(.SHOULDER, side, -sgn), bind(.ARM_OUT, side, -1), bind(.ARM_TWIST, side, sgn)}}}, outward)
  cylinder(app, arm, ARM_W / 2, ARM_LEN, {0, -ARM_LEN, 0})

  fore := joint(app, arm, {{0, -ARM_LEN, 0}, NEG_Y, X}, FORE_W, {{.HINGE, {bind(.ELBOW, side, -sgn), {}, {}}}, {.PIVOT, {bind(.FORE_TWIST, side, sgn), {}, {}}}}, outward)
  box(app, fore, {FORE_W, FORE_LEN + 0.02, FORE_W * 0.9}, {0, -(FORE_LEN + 0.02) / 2, 0})

  palm := joint(app, fore, {{0, -FORE_LEN - 0.02, 0}, NEG_Y, X}, PALM_W, {{.CARDAN, {bind(.WRIST_BEND, side, -sgn), bind(.WRIST_TILT, side, -1), {}}}, {.PIVOT, {bind(.WRIST_TWIST, side, sgn), {}, {}}}})
  box(app, palm, {PALM_W, PALM_H, PALM_D}, {0, -PALM_H / 2, 0})

  knuckle_y: f32 = -PALM_H + 0.08
  knuckle_z: f32 = PALM_D / 2 + DIGIT_W / 2
  fingers := [3]geometry.Face{{{0, knuckle_y, -knuckle_z}, NEG_Y, NEG_X}, {{-PALM_W * 0.27, knuckle_y, knuckle_z}, NEG_Y, X}, {{PALM_W * 0.27, knuckle_y, knuckle_z}, NEG_Y, X}}
  for slot, slot_at in fingers {
    parent, at_slot := palm, slot
    for i in 0 ..< 3 {
      w := DIGIT_W * (1 - f32(i) * 0.12)
      digit := joint(app, parent, at_slot, DIGIT_W, {{.PIN, {bind(Channel(int(Channel.CURL_BASE) + i), side, 1), {}, {}}}}, THUMB if slot_at == 0 else linalg.QUATERNIONF32_IDENTITY)
      box(app, digit, {w, DIGIT_LEN, w}, {0, -DIGIT_LEN / 2, 0})
      parent, at_slot = digit, {{0, -DIGIT_LEN, 0}, NEG_Y, X}
    }
  }

  thigh := joint(app, pelvis, {{-sgn * DOME_W / 2, HIP_Y, 0}, -sgn * X, sgn * Z}, 1.08 * THIGH_W, {{.DISC, {bind(.HIP, side, -sgn), LOCKED, LOCKED}}}, outward)
  hip := app.first
  box(app, thigh, {THIGH_W, THIGH_LEN, THIGH_W + 0.04}, {0, -THIGH_LEN / 2, 0})

  shin := joint(app, thigh, {{0, -THIGH_LEN, 0}, NEG_Y, X}, 1.5 * SHIN_W, {{.HINGE, {bind(.KNEE, side, -sgn), {}, {}}}}, outward)
  cylinder(app, shin, SHIN_W / 2, SHIN_LEN, {0, -SHIN_LEN, 0})

  foot := joint(app, shin, {{0, -SHIN_LEN, 0}, NEG_Y, X}, SHIN_W, {{.HINGE, {bind(.ANKLE, side, -sgn), {}, {}}}})
  if side == .L do app.leg = {hip + 1, shin.bone, foot.bone}
  app.feet[side].chain = {u32(hip), u32(hip + 1), u32(thigh.bone), u32(shin.bone), u32(foot.bone)}
  app.feet[side].sole = geometry.transform_point(foot.place, {0, SOLE_Y - FOOT_H, 0})
  app.collect = side
  defer app.collect = nil
  z0: f32 = ANKLE_D / 2
  run: f32 = FOOT_LEN - z0 - TOE_D
  mid: f32 = SOLE_Y - FOOT_H / 2
  toe_h: f32 = FOOT_H * 0.45
  box(app, foot, {FOOT_W, FOOT_H, ANKLE_D}, {0, mid, 0})
  box(app, foot, {FOOT_W, FOOT_H, run}, {0, mid, z0 + run / 2}, mesh = .FOOT_SLOPE)
  box(app, foot, {FOOT_W, FOOT_H, HEEL_D}, {0, mid, -z0 - HEEL_D / 2})
  box(app, foot, {FOOT_W, FOOT_H, HEEL_CAP_D}, {0, mid, -z0 - HEEL_D - HEEL_CAP_D / 2}, linalg.quaternion_angle_axis(math.PI, Y), .HEEL_SLOPE)
  // the toes, on a hinge at the ball: they lie flat as the foot rolls over them
  toe_y: f32 = SOLE_Y - FOOT_H + toe_h / 2
  toe := joint(app, foot, {{0, toe_y, z0 + run}, Z, X}, FOOT_W * 0.6, {{.PIN, {TOE_HINGE, {}, {}}}}, linalg.quaternion_angle_axis(-math.PI / 2, X))
  app.feet[side].toe = toe.bone
  box(app, toe, {FOOT_W * 0.92, TOE_D, toe_h}, {0, -TOE_D / 2, 0})
}
