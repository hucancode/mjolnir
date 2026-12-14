// Atlas: a robot built from hinges and ball joints, driven by channels. Watch it dance, pose it, or
// watch it assemble out of its scattered pieces. Its pieces are drawn at once by mechdraw.Drawer.
// Its feet stand on the floor by mjolnir's leg and foot IK (animation.leg_measure, foot_measure,
// foot_solve): the dance only says where each sole goes, and the foot lands on its heel, stands
// flat, peels its heel up and rolls over its hinged toes, which follow it through (LagHistory).
package main

import "core:fmt"
import "core:hash"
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

PALETTE := [?][3]f32 {
  {0.65, 0.12, 0.14},
  {0.95, 0.45, 0.15},
  {0.98, 0.82, 0.25},
  {0.75, 0.88, 0.35},
  {0.2, 0.55, 0.25},
  {0.1, 0.35, 0.3},
  {0.3, 0.8, 0.75},
  {0.55, 0.82, 0.95},
  {0.15, 0.35, 0.7},
  {0.12, 0.15, 0.4},
  {0.45, 0.25, 0.65},
  {0.85, 0.55, 0.9},
  {0.92, 0.3, 0.55},
  {0.96, 0.94, 0.88},
  {0.5, 0.55, 0.6},
  {0.12, 0.14, 0.17},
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
CONE_LEN :: 0.14
HIP_W :: 0.72
HIP_H :: 0.25
DISC_T :: 0.14
DOME_W :: HIP_W * 0.6
HIP_Y :: -0.14 - HIP_H * 0.45
ARM_LEN :: 0.3
ARM_W :: 0.3
FORE_LEN :: 0.24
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
SHANK :: 0.12
FLANGE_T :: 0.16
REACH :: SHANK + FLANGE_T
WRIST_DROP :: -(2 * SHANK + FLANGE_T)
STUD_R :: 0.11

Kind :: enum {
  HINGE,
  HINGE_TWIST,
  PIN,
  DISC_HINGE,
  WRIST,
  BALL,
}

Joint :: struct {
  name:                  string,
  kind:                  Kind,
  jaw, lug_t, lug_d:     f32,
  pin_r, clr, pin_out:   f32,
  tang, disc_f, disc_m:  bool,
  ball_r, socket_t:      f32,
  stud_len, flange_w:    f32,
  flange_t:              f32,
}

WAIST :: Joint{name = "waist", kind = .BALL, ball_r = 0.17, socket_t = 0.07, stud_len = 0.05, flange_w = 0.44, flange_t = 0.06}
NECK :: Joint{name = "neck", kind = .BALL, ball_r = 0.12, socket_t = 0.06, stud_len = 0.04, flange_w = 0.34, flange_t = 0.05}
SHOULDER :: Joint{name = "shoulder", kind = .DISC_HINGE, jaw = 0.1, lug_t = 0.06, lug_d = 0.22, pin_r = 0.05, clr = 0.03}
HIP :: Joint{name = "hip", kind = .DISC_HINGE, jaw = 0.09, lug_t = 0.055, lug_d = 0.2, pin_r = 0.045, clr = 0.03}
ELBOW :: Joint{name = "elbow", kind = .HINGE_TWIST, jaw = 0.14, lug_t = 0.06, lug_d = 0.24, pin_r = 0.05, clr = 0.008, tang = true, disc_m = true}
WRIST :: Joint{name = "wrist", kind = .WRIST, jaw = 0.1, lug_t = 0.05, lug_d = 0.2, pin_r = 0.04, clr = 0.008, tang = true}
KNEE :: Joint{name = "knee", kind = .HINGE, jaw = 0.15, lug_t = 0.07, lug_d = 0.3, pin_r = 0.06, clr = 0.03, tang = true, disc_f = true, disc_m = true}
ANKLE :: Joint{name = "ankle", kind = .HINGE, jaw = 0.14, lug_t = 0.065, lug_d = 0.26, pin_r = 0.055, clr = 0.03, tang = true, disc_f = true, disc_m = true}
TOE :: Joint{name = "toe", kind = .PIN, jaw = 0.2, lug_t = 0.02, pin_r = 0.035, clr = 0.005, pin_out = 0.01}
KNUCKLE :: Joint{name = "knuckle", kind = .PIN, jaw = 0.06, lug_t = 0.01, pin_r = 0.035, clr = 0.005, pin_out = 0.01}

Bind :: struct {
  channel: int,
  sign:    f32,
}

Axis :: enum u8 {
  X,
  Y,
  Z,
}

Bone :: struct {
  parent: int,
  offset: [3]f32,
  rest:   quaternion128,
  axis:   Axis,
  bind:   Bind,
}

Frame :: struct {
  bone:  int,
  place: geometry.Transform,
}

Mesh :: enum {
  BOX,
  CYLINDER,
  HALF_CYLINDER,
  SHOULDER_CONE,
  SPHERE,
  FOOT_SLOPE,
  HEEL_SLOPE,
}

Leg :: struct {
  hip, knee, ankle: int,
}

// Foot is a leg standing by IK: its chain (the hip's three dofs, the knee, the ankle: the foot's own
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
  bones:     [dynamic]Bone,
  // the pieces on the bones, drawn at once; a piece's colour is picked by its key and the seed
  body:      mech.Rig,
  drawer:    mechdraw.Drawer,
  units:     [Mesh]int,
  keys:      [dynamic]u32,
  build:     struct {
    t:       f32,
    playing: bool,
    // the bones when the build began: where the parts park, fixed in the world
    begun:   [dynamic]mech.Mat,
  },
  part:      string,
  count:     int,
  group:     int,
  seed:      u32,
  leg:       Leg, // the left one: both are alike
  rig:       animation.Pose, // the bones as mjolnir's animation sees them, posed by the channels then IK
  feet:      [Side]Foot,
  foot_ik:   bool,
  collect:   Maybe(Side), // building a foot: its pieces' corners go to bone_corners
  bone_corners: [Side][dynamic]animation.BoneCorner,
  corners:   [dynamic][3]f32, // foot_measure's
  conforms:  [dynamic]animation.FootConform,
  thigh:     f32,
  shin:      f32,
  hip_y:     f32,
  ankle_y:   f32,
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
  disc_r := shoulder_disc_radius()
  meshes := [Mesh]geometry.Mesh {
    .BOX           = geometry.make_cube(),
    .CYLINDER      = geometry.make_cylinder(segments = 24, height = 1),
    .HALF_CYLINDER = geometry.make_cylinder(segments = 16, height = 1, arc = math.PI),
    .SHOULDER_CONE = geometry.make_cone(segments = 24, height = 1, top_radius = disc_r / (disc_r + 0.07)),
    .SPHERE        = geometry.make_sphere(),
    .FOOT_SLOPE    = geometry.make_wedge(0.55),
    .HEEL_SLOPE    = geometry.make_wedge(0.7),
  }
  for mesh, m in meshes do app.units[m] = mechdraw.drawer_unit(&app.drawer, r, mesh)
  build(app)
  recolor(app)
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
  delete(app.keys)
  delete(app.build.begun)
  for &f in app.feet do animation.lag_history_destroy(&f.history)
  for c in app.bone_corners do delete(c)
  delete(app.corners)
  delete(app.conforms)
  delete(app.rig.local)
  delete(app.rig.positions)
  delete(app.rig.rotations)
  delete(app.rig.scales)
  delete(app.rig.parents)
  delete(app.rig.order)
  delete(app.rig.lengths)
  delete(app.rig.rest)
  delete(app.rig.limits)
  choreo_destroy(&app.choreo)
  delete(app.bones)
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
  show(app)
}

// show draws the pieces on the bones as solved, or flying to them while the robot assembles.
show :: proc(app: ^App) {
  body := app.body
  bones := make([]mech.Mat, len(app.bones), context.temp_allocator)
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
  mechdraw.drawer_add(&app.drawer, body, placed)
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
  rig_init(app)
  rest: Pose
  solve(app, rest[:])
  leg := app.leg
  hip, knee, ankle := app.rig.positions[leg.hip], app.rig.positions[leg.knee], app.rig.positions[leg.ankle]
  app.thigh, app.shin = linalg.length(hip - knee), linalg.length(knee - ankle)
  app.hip_y, app.ankle_y = hip.y, ankle.y
  app.root_y = -(ankle.y - REACH + SOLE_Y - FOOT_H)
  // standing on the floor at rest, each leg read for IK: how it bends, its foot's corners
  solve(app, rest[:], {0, app.root_y, 0})
  for side in Side {
    f := &app.feet[side]
    f.leg = animation.leg_measure(app.rig, f.chain[:], f.sole, ends = 1)
    f.foot = animation.foot_measure(app.rig, f.chain[:], f.leg, app.bone_corners[side][:], &app.corners, &app.conforms)
    f.history = animation.lag_history_make(32, 3)
  }
}

// rig_init makes the bones' animation.Pose: each bone's rest on its parent, and its stops: its
// channel's range about its axis, the rest locked; a toe hinges freely enough to lie flat, an ankle
// as a real one does.
rig_init :: proc(app: ^App) {
  n := len(app.bones)
  app.rig = {
    local      = make([]geometry.Transform, n),
    positions  = make([][3]f32, n),
    rotations  = make([]quaternion128, n),
    scales     = make([][3]f32, n),
    parents    = make([]i32, n),
    order      = make([]u32, n),
    lengths    = make([]f32, n),
    rest       = make([]geometry.Transform, n),
    limits     = make([]animation.JointLimit, n),
    root_world = linalg.MATRIX4F32_IDENTITY,
    root_inv   = linalg.MATRIX4F32_IDENTITY,
  }
  for b, i in app.bones {
    app.rig.parents[i], app.rig.order[i] = i32(b.parent), u32(i)
    app.rig.rest[i] = {b.offset, b.rest, 1}
    app.rig.lengths[i] = linalg.length(b.offset)
    app.rig.scales[i] = 1
    if b.bind.sign == 0 do continue
    c, _ := channel_of(b.bind.channel)
    lo, hi := b.bind.sign * CONTROLS[c].min, b.bind.sign * CONTROLS[c].max
    app.rig.limits[i].lo[b.axis], app.rig.limits[i].hi[b.axis] = min(lo, hi), max(lo, hi)
  }
  // the legs' mechanical range, past what the sliders ask: a crouch folds the knee deep, the hip
  // and ankle following (the sliders' ranges are the dance's, not the joints')
  stretch :: proc(l: ^animation.JointLimit, axis: Axis, most: f32) {
    // the way the channel bends it, out to `most`
    if l.hi[axis] > 0 do l.hi[axis] = most
    if l.lo[axis] < 0 do l.lo[axis] = -most
  }
  for f in app.feet {
    stretch(&app.rig.limits[f.chain[0]], app.bones[f.chain[0]].axis, 100 * DEG)
    stretch(&app.rig.limits[f.chain[3]], app.bones[f.chain[3]].axis, 150 * DEG)
    app.rig.limits[f.chain[4]] = {{-80 * DEG, 0, 0}, {80 * DEG, 0, 0}}
    app.rig.limits[f.toe] = {{-40 * DEG, 0, 0}, {40 * DEG, 0, 0}}
  }
}

// recolor gives every piece the colour its key picks with the current seed.
recolor :: proc(app: ^App) {
  for &p, i in app.body.pieces {
    c := PALETTE[(app.keys[i] ~ app.seed) % len(PALETTE)]
    p.color = {c.r, c.g, c.b, 1}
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
    if .SUBMIT in mu.button(ctx, "New colors") {
      app.seed = rand.uint32()
      recolor(app)
    }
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

at :: proc(f: Frame, position: [3]f32, rotation := linalg.QUATERNIONF32_IDENTITY) -> Frame {
  return {f.bone, geometry.transform_mul(f.place, {position, rotation, 1})}
}

part :: proc(app: ^App, name: string) {
  app.part, app.count, app.group = name, 0, -1
}

piece :: proc(app: ^App, f: Frame, mesh: Mesh, scale: [3]f32, position: [3]f32 = {}, rotation := linalg.QUATERNIONF32_IDENTITY, next := true) {
  placed := geometry.transform_mul(f.place, {position, rotation, scale})
  if side, ok := app.collect.?; ok && (mesh == .BOX || mesh == .FOOT_SLOPE || mesh == .HEEL_SLOPE) {
    for c in CUBE_CORNERS do append(&app.bone_corners[side], animation.BoneCorner{u32(f.bone), geometry.transform_point(placed, c)})
  }
  key := hash.fnv32a(transmute([]u8)fmt.tprintf("%s %d", app.part, app.count))
  if app.group < 0 do app.group = mech.rig_group(&app.body, f.bone)
  mech.rig_piece(&app.body, f.bone, app.units[mesh], app.group, placed)
  append(&app.keys, key)
  if next do app.count += 1
}

box :: proc(app: ^App, f: Frame, size, position: [3]f32, rotation := linalg.QUATERNIONF32_IDENTITY, mesh := Mesh.BOX) {
  piece(app, f, mesh, size / 2, position, rotation)
}

cylinder :: proc(app: ^App, f: Frame, radius, height: f32, position: [3]f32 = {}, rotation := linalg.QUATERNIONF32_IDENTITY, mesh := Mesh.CYLINDER, next := true) {
  center := position + linalg.mul(rotation, [3]f32{0, height / 2, 0})
  piece(app, f, mesh, {radius, height, radius}, center, rotation, next)
}

bone :: proc(app: ^App, parent: int, offset: [3]f32 = {}, rest := linalg.QUATERNIONF32_IDENTITY, axis := Axis.X, bind := Bind{}) -> int {
  append(&app.bones, Bone{parent, offset, rest, axis, bind})
  mech.rig_frame(&app.body, parent, .FIXED, {offset, rest, 1})
  return len(app.bones) - 1
}

// solve poses the bones by `channels` (each bone turned about its axis on its rest), the root at
// `origin`: app.rig, for IK to edit and the scene to show.
solve :: proc(app: ^App, channels: []f32, origin: [3]f32 = {}) {
  for b, i in app.bones {
    axis: [3]f32
    axis[b.axis] = 1
    app.rig.local[i] = {b.offset, linalg.normalize(b.rest * linalg.quaternion_angle_axis_f32(b.bind.sign * channels[b.bind.channel], axis)), 1}
    if b.parent < 0 do app.rig.local[i].position += origin
  }
  animation.pose_compose(app.rig)
}

mounts :: proc(j: Joint) -> (a, b: geometry.Face) {
  switch j.kind {
  case .BALL:
    return {{0, -(j.ball_r * 0.55 + j.flange_t), 0}, NEG_Y, Z}, {{0, j.ball_r + j.stud_len + j.flange_t, 0}, Y, Z}
  case .PIN:
    return {{}, Y, X}, {{}, NEG_Y, X}
  case .HINGE, .HINGE_TWIST, .DISC_HINGE, .WRIST:
  }
  return {{0, REACH, 0}, Y, X}, {{0, -REACH, 0}, NEG_Y, X}
}

joint :: proc(app: ^App, parent: Frame, slot: geometry.Face, j: Joint, binds: [3]Bind, child: geometry.Face) -> Frame {
  a, b := mounts(j)
  frame := Frame{parent.bone, geometry.transform_mul(parent.place, geometry.seat(slot, a))}
  part(app, j.name)
  #partial switch j.kind {
  case .HINGE, .HINGE_TWIST, .WRIST:
    hinge_female(app, frame, j, j.disc_f)
  case .PIN:
    hinge_pin(app, frame, j)
  case .BALL:
    ball_female(app, frame, j)
  }
  dofs: [3]struct {
    axis:     Axis,
    offset:   [3]f32,
    rest:     quaternion128,
  }
  for &d in dofs do d.rest = linalg.QUATERNIONF32_IDENTITY
  count := 1
  switch j.kind {
  case .HINGE, .PIN:
  case .HINGE_TWIST:
    dofs[1].axis, count = .Y, 2
  case .DISC_HINGE:
    dofs[0].axis, dofs[2].axis, count = .Y, .Y, 3
    dofs[1].rest = linalg.quaternion_angle_axis(math.PI / 2, X)
  case .WRIST:
    dofs[1].offset, dofs[1].rest = {0, WRIST_DROP, 0}, linalg.quaternion_angle_axis(-math.PI / 2, Y)
    dofs[2].axis, count = .Y, 3
  case .BALL:
    dofs[1].axis, dofs[2].axis, count = .Y, .Z, 3
  }
  // the first dof turns on the female half, each next one on the one before
  dofs[0].offset, dofs[0].rest = frame.place.position, frame.place.rotation
  bones: [3]int
  on := frame.bone
  for d, i in dofs[:count] {
    bones[i] = bone(app, on, d.offset, d.rest, d.axis, binds[i])
    on = bones[i]
  }
  ride :: proc(bone: int) -> Frame {
    return {bone, geometry.TRANSFORM_IDENTITY}
  }
  #partial switch j.kind {
  case .HINGE, .HINGE_TWIST:
    hinge_male(app, ride(bones[0]), j, true, j.disc_m, j.tang)
  case .DISC_HINGE:
    hinge_female(app, ride(bones[0]), j, true)
    hinge_male(app, ride(bones[1]), j, true, true, true)
  case .WRIST:
    hinge_male(app, ride(bones[0]), j, false, false, true)
    hinge_female(app, at(ride(bones[0]), dofs[1].offset, dofs[1].rest), j, true)
    hinge_male(app, ride(bones[1]), j, true, true, true)
  case .BALL:
    ball_male(app, ride(bones[2]), j)
  }
  return {bones[count - 1], geometry.seat(b, child)}
}

jaw_width :: proc(j: Joint) -> f32 {
  return j.jaw + 2 * j.lug_t + 2 * j.clr
}

lug :: proc(app: ^App, f: Frame, j: Joint, thickness, x, up: f32) {
  piece(app, f, .CYLINDER, {j.lug_d / 2, thickness - 0.002, j.lug_d / 2}, {x, 0, 0}, linalg.quaternion_angle_axis(-math.PI / 2, Z), false)
  box(app, f, {thickness, SHANK, j.lug_d}, {x, up * SHANK / 2, 0})
}

fork :: proc(app: ^App, f: Frame, j: Joint, jaw, up: f32, tang: bool) {
  if tang {
    lug(app, f, j, jaw + 2 * j.lug_t, 0, up)
    return
  }
  x := jaw / 2 + j.lug_t / 2
  lug(app, f, j, j.lug_t, -x, up)
  lug(app, f, j, j.lug_t, x, up)
}

hinge_base :: proc(app: ^App, f: Frame, j: Joint, up: f32, disc: bool) {
  width := (jaw_width(j) if up > 0 else j.jaw) + 2 * j.lug_t
  y := up * (SHANK + FLANGE_T / 2)
  if disc do cylinder(app, f, math.hypot(width, j.lug_d) / 2, FLANGE_T, {0, y - FLANGE_T / 2, 0})
  else do box(app, f, {width, FLANGE_T, j.lug_d}, {0, y, 0})
}

hinge_pin :: proc(app: ^App, f: Frame, j: Joint) {
  half := jaw_width(j) / 2 + j.lug_t + max(0.005, j.pin_out)
  piece(app, f, .CYLINDER, {j.pin_r, 2 * half, j.pin_r}, {}, linalg.quaternion_angle_axis(-math.PI / 2, Z))
}

hinge_female :: proc(app: ^App, f: Frame, j: Joint, disc: bool) {
  fork(app, f, j, jaw_width(j), 1, false)
  hinge_base(app, f, j, 1, disc)
  hinge_pin(app, f, j)
}

hinge_male :: proc(app: ^App, f: Frame, j: Joint, base, disc, tang: bool) {
  fork(app, f, j, j.jaw, -1, tang)
  if base do hinge_base(app, f, j, -1, disc)
}

ball_female :: proc(app: ^App, f: Frame, j: Joint) {
  drop := j.ball_r * 0.55
  cylinder(app, f, j.flange_w / 2, j.flange_t, {0, -drop - j.flange_t, 0})
  cylinder(app, f, j.ball_r + 0.02 + j.socket_t, drop, {0, -drop, 0})
}

ball_male :: proc(app: ^App, f: Frame, j: Joint) {
  top := j.ball_r + j.stud_len
  piece(app, f, .SPHERE, {j.ball_r, j.ball_r, j.ball_r})
  cylinder(app, f, STUD_R, top)
  cylinder(app, f, j.flange_w * 0.375, j.flange_t, {0, top, 0})
}

build :: proc(app: ^App) {
  pelvis := Frame{bone(app, -1), geometry.TRANSFORM_IDENTITY}
  part(app, "pelvis")
  cylinder(app, pelvis, HIP_W / 2, DISC_T, {0, -DISC_T, 0})
  cylinder(app, pelvis, HIP_H, DOME_W, {-DOME_W / 2, -DISC_T, 0}, linalg.quaternion_angle_axis(math.PI / 2, Y) * linalg.quaternion_angle_axis(math.PI / 2, X), .HALF_CYLINDER)

  torso := joint(app, pelvis, {{}, Y, Z}, WAIST, {{chan(.WAIST_BEND), 1}, {chan(.TWIST), 1}, {chan(.WAIST_TILT), 1}}, {{}, NEG_Y, Z})
  part(app, "torso")
  cw: f32 = CHEST_W - 2 * FLANK_R
  box(app, torso, {CHEST_W * 0.55, TAPER_H + 0.06, CHEST_D * 0.75}, {0, TAPER_H / 2, 0})
  box(app, torso, {cw, CHEST_H, 2 * FLANK_R}, {0, CHEST_Y + CHEST_H / 2, 0})
  for s in ([2]f32{1, -1}) do cylinder(app, torso, FLANK_R, CHEST_H - 0.002, {s * cw / 2, CHEST_Y + 0.001, 0}, linalg.quaternion_angle_axis(s * math.PI / 2, Y), .HALF_CYLINDER)
  box(app, torso, {cw * 0.85, CHEST_H * 0.72, 0.06}, {0, CHEST_Y + CHEST_H * 0.56, FLANK_R + 0.01})
  cylinder(app, torso, 0.17, 0.1, {0, CHEST_TOP, 0})
  disc_r := shoulder_disc_radius()
  for s in ([2]f32{1, -1}) do cylinder(app, torso, disc_r + 0.07, CONE_LEN, {s * (CHEST_W / 2 - CONE_LEN), SHOULDER_Y, 0}, linalg.quaternion_angle_axis(-s * math.PI / 2, Z), .SHOULDER_CONE)

  head := joint(app, torso, {{0, NECK_Y, 0}, Y, Z}, NECK, {{chan(.HEAD_PITCH), 1}, {chan(.HEAD_YAW), 1}, {}}, {{}, NEG_Y, Z})
  part(app, "head")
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
  bind :: proc(c: Channel, side: Side, sign: f32) -> Bind {
    return {chan(c, side), sign}
  }
  flip :: proc(f: [3]f32, side: Side) -> [3]f32 {
    return f if side == .L else -f
  }

  arm := joint(app, torso, {{-sgn * CHEST_W / 2, SHOULDER_Y, 0}, -sgn * X, sgn * Z}, SHOULDER, {bind(.SHOULDER, side, -sgn), bind(.ARM_OUT, side, -1), bind(.ARM_TWIST, side, sgn)}, {{}, Y, Z})
  part(app, "upper arm")
  cylinder(app, arm, ARM_W / 2, ARM_LEN + 0.08, {0, -ARM_LEN - 0.02, 0})
  cylinder(app, arm, ARM_W * 0.4, ARM_W + 0.14, {-(ARM_W + 0.14) / 2, -ARM_LEN, 0}, linalg.quaternion_angle_axis(-math.PI / 2, Z))

  fore := joint(app, arm, {{0, -ARM_LEN, 0}, NEG_Y, X}, ELBOW, {bind(.ELBOW, side, -sgn), bind(.FORE_TWIST, side, sgn), {}}, {{}, Y, X})
  part(app, "forearm")
  box(app, fore, {FORE_W, FORE_LEN + 0.02, FORE_W * 0.9}, {0, -(FORE_LEN + 0.02) / 2, 0})

  palm := joint(app, fore, {{0, -FORE_LEN - 0.02, 0}, NEG_Y, X}, WRIST, {bind(.WRIST_BEND, side, -sgn), bind(.WRIST_TILT, side, 1), bind(.WRIST_TWIST, side, sgn)}, {{}, Y, flip(Z, side)})
  part(app, "palm")
  box(app, palm, {PALM_W, PALM_H, PALM_D}, {0, -PALM_H / 2 + 0.02, 0})

  knuckle_y: f32 = -PALM_H + 0.08
  knuckle_z: f32 = PALM_D / 2 + DIGIT_W / 2
  fingers := [3]geometry.Face{{{0, knuckle_y, -knuckle_z}, NEG_Y, NEG_X}, {{-PALM_W * 0.27, knuckle_y, knuckle_z}, NEG_Y, X}, {{PALM_W * 0.27, knuckle_y, knuckle_z}, NEG_Y, X}}
  for slot in fingers {
    parent, at_slot := palm, slot
    for i in 0 ..< 3 {
      w := DIGIT_W * (1 - f32(i) * 0.12)
      digit := joint(app, parent, at_slot, KNUCKLE, {bind(Channel(int(Channel.CURL_BASE) + i), side, 1), {}, {}}, {{}, Y, X})
      part(app, fmt.tprintf("digit %d", i))
      box(app, digit, {w, DIGIT_LEN + 0.05, w}, {0, -(DIGIT_LEN + 0.05) / 2 + 0.02, 0})
      parent, at_slot = digit, {{0, -DIGIT_LEN, 0}, NEG_Y, X}
    }
  }

  thigh := joint(app, pelvis, {{-sgn * DOME_W / 2, HIP_Y, 0}, -sgn * X, sgn * Z}, HIP, {bind(.HIP, side, -sgn), {}, {}}, {{}, Y, Z})
  part(app, "thigh")
  box(app, thigh, {THIGH_W, THIGH_LEN + 0.1, THIGH_W + 0.04}, {0, -(THIGH_LEN + 0.1) / 2 + 0.07, 0})
  cylinder(app, thigh, THIGH_W * 0.38, THIGH_W + 0.16, {-(THIGH_W + 0.16) / 2, -THIGH_LEN, 0}, linalg.quaternion_angle_axis(-math.PI / 2, Z))

  shin := joint(app, thigh, {{0, -THIGH_LEN, 0}, NEG_Y, X}, KNEE, {bind(.KNEE, side, -sgn), {}, {}}, {{}, Y, X})
  part(app, "shin")
  cylinder(app, shin, SHIN_W / 2, SHIN_LEN + 0.06, {0, -SHIN_LEN - 0.02, 0})

  foot := joint(app, shin, {{0, -SHIN_LEN, 0}, NEG_Y, X}, ANKLE, {bind(.ANKLE, side, -sgn), {}, {}}, {{}, Y, flip(X, side)})
  part(app, "foot")
  if side == .L do app.leg = {thigh.bone, shin.bone, foot.bone}
  // the hip's three dofs (the swing, then two locked), the knee, the ankle; the sole under it
  hip := u32(thigh.bone - 2)
  app.feet[side].chain = {hip, hip + 1, u32(thigh.bone), u32(shin.bone), u32(foot.bone)}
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
  toe := joint(app, foot, {{0, toe_y, z0 + run}, Z, X}, TOE, {{}, {}, {}}, {{}, Y, X})
  app.feet[side].toe = toe.bone
  part(app, "toe")
  box(app, toe, {FOOT_W * 0.92, TOE_D, toe_h}, {0, -TOE_D / 2, 0})
}

shoulder_disc_radius :: proc() -> f32 {
  return math.hypot(jaw_width(SHOULDER) + 2 * SHOULDER.lug_t, SHOULDER.lug_d) / 2
}
