package mech

import "../animation"
import "core:log"
import "core:math"
import "core:math/linalg"

// Leg is a chain of frames, hip first, ending in a foot at `sole` in the last frame's space. Its first `girdle` frames
// are the girdle (a shoulder blade, a hip: slides and the turns that aim the leg); the rest are the limb, hinges that
// all turn about one axis, so the limb bends in a plane: the first two are the upper and the lower leg, the ones after
// them carry the distal segments (a wrist, a hock, the paw), the last the sole. Its foot steps after the body once per
// gait cycle, lifting `phase` (0..1) into it.
Leg :: struct {
  chain:  [MAX_LEG]i32,
  count:  i32,
  girdle: i32,
  sole:   [3]f32,
  phase:  f32,
}

// MAX_LEG is the most frames one leg chains.
MAX_LEG :: 8

// Pattern sets the order legs step in, from each leg's side (0 or 1) and place from the front
// (0 first) among the n legs of its side:
//   ALTERNATE  neighbours and opposite legs in counter-phase: a biped's walk, a quadruped's trot, an
//              insect's tripod
//   WAVE       a wave running from front to back down each side, the sides half a cycle apart: a
//              centipede, a millipede
//   WALK       each side front after back, a quarter cycle apart, the sides half a cycle apart: a
//              quadruped's walk
Pattern :: enum u8 {
  ALTERNATE,
  WAVE,
  WALK,
}

// pattern_phase is where in the cycle the leg on `side`, `place` from the front of `n`, steps.
pattern_phase :: proc(pattern: Pattern, side, place, n: int) -> f32 {
  switch pattern {
  case .ALTERNATE:
    return f32((side + place) % 2) * 0.5
  case .WAVE:
    return math.mod(f32(place) / f32(max(n, 1)) + f32(side) * 0.5, 1)
  case .WALK:
    return f32(side) * 0.5 + f32(n - 1 - place) / f32(max(n, 1)) * 0.5
  }
  return 0
}

// Gait is how legs step: a foot is in the air `swing` of each cycle, arching `height` up; a cycle carries the body
// `stride`, so it takes stride / speed seconds, held within period. A leg's girdle slides rise `shrug` (0..1) of the
// way its foot lifts, then sinks by SINK of `height` through the stance so it never rests, and its upper leg swings `lean` (0..1) of the way its foot swings about the hip.
// A planted foot and toe lie flat. Off the ground they relax to the way they stand, then bend by `foot` and `toe` radians
// (the foot pointing down, the toe curling in, as it lifts off, the foot pointing up and the toe curling out as it
// comes down); the foot is a leg's distal segments but the last, which is the toe when there are two or more.
Gait :: struct {
  stride, swing, height, shrug, lean, foot, toe: f32,
  period:                                        [2]f32,
}

// Ground is how high the ground is under (x, z), world space; nil is the plane y = 0.
Ground :: #type proc(x, z: f32) -> f32

// leg_add adds a leg chaining `chain`, its first `girdle` frames the girdle, its foot at `sole` in the last frame,
// stepping `phase` into the cycle.
leg_add :: proc(legs: ^[dynamic]Leg, chain: []int, girdle: int, sole: [3]f32, phase: f32) {
  if len(chain) - girdle < 2 do log.warn("mech: a leg needs an upper and a lower leg after its girdle")
  l := Leg{count = i32(min(len(chain), MAX_LEG)), girdle = i32(girdle), sole = sole, phase = phase}
  for f, k in chain[:l.count] do l.chain[k] = i32(f)
  append(legs, l)
}

// gait_step steps every leg's foot (`strides`) after the body over dt and poses the leg on it, writing its values.
// `world` is the pose's frames (frames_world) under `root`, and `rest` the frames at rest (frames_world of the stance
// under the identity); the body moves at `speed`. Run frames_world again after it for the posed legs.
//
// A leg is posed from its foot back, in the plane its hinges bend in:
//   the distal segments lie flat while planted (a frame stands flat with an axis of it along the ground or up, the quarter turn
//   nearest to the way it stands) and, in the air, bend by `foot` and `toe` about the way they stand (foot_pose);
//   the lower and upper leg reach their wrist by the law of cosines, bending the way they stand bent;
//   the girdle lifts with the foot, rolls the plane onto the foot, yaws it to the facing the foot landed with and swings
//   the upper leg about the hip with the foot.
gait_step :: proc(rig: Rig, legs: []Leg, strides: []animation.Stride, gait: Gait, rest, world: []Mat, root: Mat, speed, dt: f32, values: []f32, ground: Ground = nil) {
  period := clamp(gait.stride / max(speed, 1e-4), gait.period[0], gait.period[1])
  scale := linalg.length(mat_vector(root, {0, 1, 0}))
  heading := math.atan2(root[0, 2], root[2, 2])
  for l, i in legs {
    hip := l.chain[0]
    last := l.chain[l.count - 1]
    stand := mat_point(rest[last], l.sole)
    foot_rest := stand - mat_position(rest[hip])
    at := mat_position(world[hip])
    offset := mat_vector(root, foot_rest)
    floor := ground(at.x + offset.x, at.z + offset.z) if ground != nil else 0
    offset.y = floor + stand.y * scale - at.y
    params := animation.LegParams {
      offset         = offset,
      lift_height    = gait.height,
      lift_frequency = period,
      lift_duration  = gait.swing * period,
      time_offset    = (1 - l.phase) * period,
    }
    animation.stride_follow(&strides[i], params, dt, at, heading)
    stride := strides[i]
    way := stride.target - stride.last_target
    way.y = 0
    pose := Pose{rig, l, rest, root, values, stride.foot, at + offset, stride.yaw, way, gait, scale, stride.step}
    sink := math.sin(math.PI * max(stride.step - 1, 0)) * SINK * gait.height
    leg_lift(pose, world, (stride.foot.y - floor - stand.y * scale - sink) / scale * gait.shrug)
    for _ in 0 ..< LEG_PASSES do leg_pose(pose, world)
  }
}

// SINK is how far the girdle sinks through a stance, as a share of the gait's height: it rises with the foot, sinks
// after the foot lands and is back level as the next lift begins, so it is always moving.
@(private = "file")
SINK :: f32(0.3)

// LEG_PASSES is how many rounds a leg takes to settle: the girdle moves the limb's root, the limb's stops bend its reach.
@(private = "file")
LEG_PASSES :: 3

// Pose is one leg being posed: where its foot goes (`target`, world space, `home` under the body) facing `yaw`, moving `way`, and how far
// through its step it is (animation.Stride), with what the pose is made against.
@(private = "file")
Pose :: struct {
  rig:    Rig,
  leg:    Leg,
  rest:   []Mat,
  root:   Mat,
  values: []f32,
  target: [3]f32,
  home:   [3]f32,
  yaw:    f32,
  way:    [3]f32,
  gait:   Gait,
  scale:  f32,
  step:   f32,
}

UP :: [3]f32{0, 1, 0}

// leg_frames places leg l's frames under the frame its hip hangs from, as `values` pose them.
@(private = "file")
leg_frames :: proc(p: Pose, world: []Mat, out: []Mat) {
  hip := p.rig.frames[p.leg.chain[0]]
  parent := world[hip.parent] if hip.parent >= 0 else p.root
  for k in 0 ..< p.leg.count {
    out[k] = parent * joint_local(p.rig.frames[p.leg.chain[k]], p.values)
    parent = out[k]
  }
}

// leg_lift raises the girdle's slides `lift` (world up, in the rig's units), within their stops.
@(private = "file")
leg_lift :: proc(p: Pose, world: []Mat, lift: f32) {
  placed := make([]Mat, p.leg.count, context.temp_allocator)
  leg_frames(p, world, placed)
  for k in 0 ..< int(p.leg.girdle) {
    f := p.rig.frames[p.leg.chain[k]]
    if f.kind != .SLIDE do continue
    parent := placed[k - 1] if k > 0 else world[f.parent] if f.parent >= 0 else p.root
    for v in 0 ..< 3 do if f.lo[v] < f.hi[v] {
      along := linalg.dot(linalg.normalize0(mat_vector(parent, frame_axis(f, v))), UP)
      at := int(f.first) + v
      p.values[at] = clamp(p.values[at] + along * lift * f.turn[v], f.lo[v], f.hi[v])
    }
    return
  }
}

// leg_pose runs one round: the girdle aims the limb's plane at the foot and faces it, the limb reaches in the plane.
@(private = "file")
leg_pose :: proc(p: Pose, world: []Mat) {
  placed := make([]Mat, p.leg.count, context.temp_allocator)
  leg_frames(p, world, placed)
  leg_aim(p, world, placed)
  leg_frames(p, world, placed)
  leg_reach(p, world, placed)
}

// leg_axis is the axis, world space, frame k of the leg turns about by its value v.
@(private = "file")
leg_axis :: proc(p: Pose, world: []Mat, placed: []Mat, k, v: int) -> [3]f32 {
  f := p.rig.frames[p.leg.chain[k]]
  parent := placed[k - 1] if k > 0 else world[f.parent] if f.parent >= 0 else p.root
  return linalg.normalize0(mat_vector(parent, frame_axis(f, v)))
}

// leg_aim turns the girdle: rolled (about the horizontal across the limb's hinge axis) until the foot lies in the limb's
// plane, and yawed until the toes face the way the foot landed. The pitch of the hinge axis itself is never given.
@(private = "file")
leg_aim :: proc(p: Pose, world: []Mat, placed: []Mat) {
  g := int(p.leg.girdle)
  if g == 0 do return
  a := leg_axis(p, world, placed, g, 0)
  across := linalg.cross(a, UP)
  if linalg.length2(across) < 1e-6 do return
  roll_axis := linalg.normalize(across)
  shoulder := mat_position(placed[g])
  sole := mat_point(placed[p.leg.count - 1], p.leg.sole)
  to_foot := p.target - shoulder
  off_plane := linalg.dot(a, to_foot) - linalg.dot(a, sole - shoulder)
  lever := linalg.dot(roll_axis, linalg.cross(a, to_foot))
  turn: [3]f32
  if abs(lever) > 1e-4 do turn = roll_axis * (-off_plane / lever)
  toes := mat_vector(placed[p.leg.count - 1], {0, 0, 1})
  toes_rest := mat_vector(p.rest[p.leg.chain[p.leg.count - 1]], {0, 0, 1})
  yaw := p.yaw + math.atan2(toes_rest.x, toes_rest.z) - math.atan2(toes.x, toes.z)
  turn += UP * math.remainder(yaw, math.TAU)
  hip := 0
  for hip < g - 1 && p.rig.frames[p.leg.chain[hip]].kind == .SLIDE do hip += 1
  pl, rest_pl := plane_of(a), plane_of(mat_vector(p.rest[p.leg.chain[g]], {1, 0, 0}))
  pivot := mat_position(placed[hip])
  swung := angle2(plane_point(pl, p.target - pivot)) - angle2(plane_point(pl, p.home - pivot))
  standing := angle2(plane_point(rest_pl, mat_position(p.rest[p.leg.chain[g]]) - mat_position(p.rest[p.leg.chain[hip]])))
  upper := angle2(plane_point(pl, shoulder - pivot))
  swing := math.remainder(standing + p.gait.lean * swung - upper, math.TAU)
  swinging := true
  for k in 0 ..< g {
    f := p.rig.frames[p.leg.chain[k]]
    if f.kind == .SLIDE || f.kind == .FIXED do continue
    for v in 0 ..< KIND_VALUES[f.kind] {
      at := int(f.first) + v
      axis := leg_axis(p, world, placed, k, v)
      about := linalg.dot(axis, a)
      amount := linalg.dot(turn, axis)
      if swinging && abs(about) > 0.99 {
        amount += swing * about
        swinging = false
      }
      p.values[at] += amount * f.turn[v]
      if f.lo[v] < f.hi[v] do p.values[at] = clamp(p.values[at], f.lo[v], f.hi[v])
    }
  }
}

// Plane is the limb's: its hinge axis `a` and the two axes `e1` (forward) and `e2` that turn right-handed about it.
@(private = "file")
Plane :: struct {
  a, e1, e2: [3]f32,
}

@(private = "file")
plane_of :: proc(a: [3]f32) -> Plane {
  e1 := linalg.normalize0(linalg.cross(a, UP))
  return {a, e1, linalg.cross(a, e1)}
}

@(private = "file")
plane_point :: proc(pl: Plane, v: [3]f32) -> [2]f32 {
  return {linalg.dot(v, pl.e1), linalg.dot(v, pl.e2)}
}

@(private = "file")
turn2 :: proc(v: [2]f32, phi: f32) -> [2]f32 {
  c, s := math.cos(phi), math.sin(phi)
  return {c * v.x - s * v.y, s * v.x + c * v.y}
}

@(private = "file")
angle2 :: proc(v: [2]f32) -> f32 {
  return math.atan2(v.y, v.x)
}

// frame_angle is how far frame matrix m has turned about the plane's axis, read off its y axis.
@(private = "file")
frame_angle :: proc(pl: Plane, m: Mat) -> f32 {
  return angle2(plane_point(pl, mat_vector(m, {0, 1, 0})))
}

// leg_reach poses the limb's hinges so the sole lands on the target. In the plane each frame has turned by the sum
// of the hinges up the chain and the turns it is bolted with, so a hinge moves by how much more its frame turns than the frame above it.
@(private = "file")
leg_reach :: proc(p: Pose, world: []Mat, placed: []Mat) {
  g, n := int(p.leg.girdle), int(p.leg.count)
  limb := n - g
  if limb < 2 do return
  pl := plane_of(leg_axis(p, world, placed, g, 0))
  if linalg.length2(pl.e1) < 0.5 do return
  rest_pl := plane_of(mat_vector(p.rest[p.leg.chain[g]], {1, 0, 0}))
  here := make([]f32, limb, context.temp_allocator) // each frame's turn now
  stand := make([]f32, limb, context.temp_allocator) // and as it stands at rest
  joint := make([][2]f32, limb + 1, context.temp_allocator) // each segment as it lies unturned; the last runs to the sole
  above := frame_angle(pl, placed[g - 1] if g > 0 else p.root)
  for k in 0 ..< limb {
    here[k] = frame_angle(pl, placed[g + k])
    stand[k] = frame_angle(rest_pl, p.rest[p.leg.chain[g + k]])
    end := mat_position(placed[g + k + 1]) if k + 1 < limb else mat_point(placed[n - 1], p.leg.sole)
    joint[k] = turn2(plane_point(pl, end - mat_position(placed[g + k])), -here[k])
  }
  level := angle2(plane_point(pl, UP))
  tip := math.sign(plane_point(pl, p.way).x) // the turn that tips what points the way the foot goes down
  shaped, flex := foot_pose(p.step)
  shoulder := mat_position(placed[g])
  target := plane_point(pl, p.target - shoulder)
  turned := make([]f32, limb, context.temp_allocator) // the new turn of each frame
  wrist := target
  for k in 2 ..< limb {
    below, was := here[1], here[1]
    if k > 2 do below, was = turned[k - 1], here[k - 1]
    amount := p.gait.toe if k == limb - 1 && limb > 3 else p.gait.foot
    flat := level + math.PI / 2 * math.round(math.remainder(stand[k] - level, math.TAU) / (math.PI / 2))
    relaxed := stand[k] + tip * amount * flex
    aim := flat + shaped * math.remainder(relaxed - flat, math.TAU)
    turned[k] = below + hinge_turn(p, world, placed, pl, g + k, math.remainder(aim - below - (here[k] - was), math.TAU)) + (here[k] - was)
  }
  for k := limb - 1; k >= 2; k -= 1 do wrist -= turn2(joint[k], turned[k])
  l1, l2 := linalg.length(joint[0]), linalg.length(joint[1])
  reach := clamp(linalg.length(wrist), abs(l1 - l2) + 1e-4, l1 + l2 - 1e-4)
  along := angle2(wrist)
  bend := math.acos(clamp((l1 * l1 + reach * reach - l2 * l2) / (2 * l1 * reach), -1, 1))
  side := bend_side(p, pl, rest_pl)
  elbow := turn2({l1, 0}, along + side * bend)
  turned[0] = angle2(elbow) - angle2(joint[0])
  wrist = wrist * (reach / max(linalg.length(wrist), 1e-6))
  turned[1] = angle2(wrist - elbow) - angle2(joint[1])
  for k in 0 ..< limb {
    f := p.rig.frames[p.leg.chain[g + k]]
    below, was := above, above
    if k > 0 do below, was = turned[k - 1], here[k - 1]
    held := math.remainder(turned[k] - below - (here[k] - was), math.TAU)
    at := int(f.first)
    p.values[at] += hinge_value(p, world, placed, pl, g + k, held)
    if f.lo[0] < f.hi[0] do p.values[at] = clamp(p.values[at], f.lo[0], f.hi[0])
  }
}

// foot_pose is how far a foot at `step` (animation.Stride) is out of lying flat, as a share (0 flat .. 1 posed), and
// the bend it is posed to in units of the gait's foot and toe: 1 as it lifts off, easing to -1 as it comes down, held
// there as it lands and eased flat again.
@(private = "file")
foot_pose :: proc(step: f32) -> (shaped, bend: f32) {
  lifting, landed := min(step, 1), max(step - 1, 0)
  return smooth(lifting / 0.15) * (1 - smooth(landed / 0.12)), math.cos(math.PI * lifting)
}

@(private = "file")
smooth :: proc(x: f32) -> f32 {
  t := clamp(x, 0, 1)
  return t * t * (3 - 2 * t)
}

// hinge_value is how much hinge k of the leg's value changes to turn it `by` about the plane's axis.
@(private = "file")
hinge_value :: proc(p: Pose, world: []Mat, placed: []Mat, pl: Plane, k: int, by: f32) -> f32 {
  f := p.rig.frames[p.leg.chain[k]]
  return by * math.sign(linalg.dot(leg_axis(p, world, placed, k, 0), pl.a)) * f.turn[0]
}

// hinge_turn is how far hinge k of the leg can turn about the plane's axis towards turning `by`: as far as its stops let it.
@(private = "file")
hinge_turn :: proc(p: Pose, world: []Mat, placed: []Mat, pl: Plane, k: int, by: f32) -> f32 {
  f := p.rig.frames[p.leg.chain[k]]
  if f.lo[0] >= f.hi[0] do return by
  v := p.values[f.first]
  unit := hinge_value(p, world, placed, pl, k, 1)
  return (clamp(v + by * unit, f.lo[0], f.hi[0]) - v) / unit
}

// bend_side is which way (+1 or -1 about the plane's axis) the limb bends its elbow off the line to its wrist: the way it
// stands bent at rest.
@(private = "file")
bend_side :: proc(p: Pose, pl, rest_pl: Plane) -> f32 {
  g := int(p.leg.girdle)
  shoulder := mat_position(p.rest[p.leg.chain[g]])
  elbow := plane_point(rest_pl, mat_position(p.rest[p.leg.chain[g + 1]]) - shoulder)
  wrist := plane_point(rest_pl, mat_position(p.rest[p.leg.chain[min(g + 2, int(p.leg.count) - 1)]]) - shoulder)
  s := math.sign(wrist.x * elbow.y - wrist.y * elbow.x)
  return s if s != 0 else 1
}
