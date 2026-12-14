package mech

import "../animation"
import "core:math"
import "core:math/linalg"

// Leg is a chain of frames (hip first, each the parent of the next) ending in a foot at `sole` in
// the last frame's space. Its foot steps after the body once per gait cycle, `phase` (0..1) into it.
Leg :: struct {
  chain: [MAX_LEG]i32,
  count: i32,
  sole:  [3]f32,
  phase: f32,
}

// MAX_LEG is the most frames one leg chains.
MAX_LEG :: 6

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

// Gait is how legs step: a foot is in the air `duty` of each cycle, lifting `height`; a cycle
// carries the body `stride`, so it takes stride / speed seconds, held within period.
Gait :: struct {
  stride, duty, height: f32,
  period:               [2]f32,
}

// Ground is how high the ground is under (x, z), world space; nil is the plane y = 0.
Ground :: #type proc(x, z: f32) -> f32

// leg_add adds a leg chaining `chain`, its foot at `sole` in the last frame, stepping `phase` into
// the cycle.
leg_add :: proc(legs: ^[dynamic]Leg, chain: []int, sole: [3]f32, phase: f32) {
  l := Leg{count = i32(min(len(chain), MAX_LEG)), sole = sole, phase = phase}
  for f, k in chain[:l.count] do l.chain[k] = i32(f)
  append(legs, l)
}

// gait_step steps every leg's foot (`strides`) after the body over dt and bends the leg to reach it,
// writing its values. `world` is the pose's frames (frames_world) under `root`, and `rest` the frames
// at rest (frames_world of the stance under the identity); the body moves at `speed`. Run
// frames_world again after it for the bent legs.
gait_step :: proc(rig: Rig, legs: []Leg, strides: []animation.Stride, gait: Gait, rest, world: []Mat, root: Mat, speed, dt: f32, values: []f32, ground: Ground = nil) {
  period := clamp(gait.stride / max(speed, 1e-4), gait.period[0], gait.period[1])
  for l, i in legs {
    hip := l.chain[0]
    foot_rest := mat_point(rest[l.chain[l.count - 1]], l.sole) - mat_position(rest[hip])
    at := mat_position(world[hip])
    offset := mat_vector(root, foot_rest)
    floor := ground(at.x + offset.x, at.z + offset.z) if ground != nil else 0
    offset.y = floor - at.y
    params := animation.LegParams {
      offset         = offset,
      lift_height    = gait.height,
      lift_frequency = period,
      lift_duration  = gait.duty * period,
      time_offset    = l.phase * period,
    }
    animation.stride_follow(&strides[i], params, dt, at)
    leg_reach(rig, l, world, values, strides[i].foot)
  }
}

// leg_reach turns leg l's values (CCD over each joint's axes, held in their stops) to bring its sole
// to `target`, world space; `world` is the pose's frames.
leg_reach :: proc(rig: Rig, l: Leg, world: []Mat, values: []f32, target: [3]f32, sweeps := 8) {
  chain := make([]Mat, l.count, context.temp_allocator)
  hip := rig.frames[l.chain[0]]
  above := world[hip.parent] if hip.parent >= 0 else world[l.chain[0]] * linalg.inverse(joint_local(hip, values))
  place :: proc(rig: Rig, l: Leg, above: Mat, values: []f32, chain: []Mat) {
    parent := above
    for k in 0 ..< l.count {
      chain[k] = parent * joint_local(rig.frames[l.chain[k]], values)
      parent = chain[k]
    }
  }
  for _ in 0 ..< sweeps {
    for k := l.count - 1; k >= 0; k -= 1 {
      f := rig.frames[l.chain[k]]
      if f.kind == .SLIDE || f.kind == .FIXED do continue
      for v in 0 ..< KIND_VALUES[f.kind] {
        place(rig, l, above, values, chain)
        parent := chain[k - 1] if k > 0 else above
        pivot := mat_position(chain[k])
        axis := linalg.normalize0(mat_vector(parent, frame_axis(f, v)))
        reach := mat_point(chain[l.count - 1], l.sole) - pivot
        want := target - pivot
        reach -= axis * linalg.dot(reach, axis)
        want -= axis * linalg.dot(want, axis)
        if linalg.length2(reach) < 1e-10 || linalg.length2(want) < 1e-10 do continue
        angle := math.atan2(linalg.dot(axis, linalg.cross(reach, want)), linalg.dot(reach, want))
        at := int(f.first) + v
        values[at] += angle / f.turn[v]
        if f.lo[v] < f.hi[v] do values[at] = clamp(values[at], f.lo[v], f.hi[v])
      }
    }
  }
}
