package animation

import "core:math"
import "core:math/linalg"

// LegParams makes a leg step: its foot stays planted while the leg's root moves, then lifts
// and lands at a new spot ahead once per cycle. Its layer's bones are the leg, hip first,
// each bone the parent of the next (bone_chain); joint limits come from bone_limits. Run one
// layer per leg and shift time_offset to set the gait. Any leg bends the way its rest pose and
// stops say (leg_measure, leg_pole): a knee forward, a hock back, a spider's knee up.
LegParams :: struct {
  offset:         [3]f32, // rest foot position relative to the leg's root, world space
  lift_height:    f32,
  lift_frequency: f32, // seconds per step cycle
  lift_duration:  f32, // seconds the foot is in the air per cycle
  time_offset:    f32, // phase shift of the step cycle
  ends:           u32, // how many bones at the leg's end are the foot's own (an ankle): they don't reach
  swivel:         f32, // radians turning the knee about the line from hip to foot
}

// Stride is a foot stepping after a moving root (LegParams' offset and lift), world space: planted,
// then lifting along a parabola to a spot ahead once per cycle. stride_follow steps it.
Stride :: struct {
  target:      [3]f32, // where the foot wants to be
  foot:        [3]f32, // where the foot is
  last_target: [3]f32, // where the foot last landed
  last_root:   [3]f32,
  time:        f32,
}

// A leg's state: its stride; how it bends (leg_measure, at rest) and how the bone it hangs from
// was turned then, skeleton space.
@(private)
Leg :: struct {
  using stride: Stride,
  rig:          LegRig,
  hip:          [4]f32, // the turn of the bone above the leg at rest (x, y, z, w)
}

@(private)
LEG_STATE :: size_of(Leg) / size_of(f32)

// A foot does not lift for a target closer than this fraction of its offset.
@(private = "file")
LEG_MIN_STEP_RATIO :: f32(0.1)

@(private)
leg_state :: #force_inline proc(state: []f32) -> ^Leg {
  return (^Leg)(raw_data(state))
}

// Step the foot after the leg's root, then reach it with IK, the leg bending as it does at rest,
// turned with the bone it hangs from.
@(private)
leg_apply :: proc(pose: Pose, bones: []u32, state: []f32, params: LegParams, delta_time: f32, fresh: bool) {
  if len(bones) < 2 do return
  leg := leg_state(state)
  above := pose.parents[bones[0]]
  if fresh {
    leg^ = {target = params.offset, foot = params.offset, last_target = params.offset}
    rest := pose_at_rest(pose)
    leg.rig = leg_measure(rest, bones, {}, params.ends)
    q := rest.rotations[above] if above >= 0 else linalg.QUATERNIONF32_IDENTITY
    leg.hip = {q.x, q.y, q.z, q.w}
  }
  root := pose.positions[bones[0]]
  stride_follow(&leg.stride, params, delta_time, to_world(pose, root))
  turn := linalg.QUATERNIONF32_IDENTITY
  if above >= 0 do turn = pose.rotations[above] * linalg.quaternion_inverse(quaternion(x = leg.hip.x, y = leg.hip.y, z = leg.hip.z, w = leg.hip.w))
  leg_reach(pose, bones, leg.rig, to_model(pose, leg.foot), params.swivel, turn)
}

// stride_follow retargets the foot from the leg root's world position, leading it by the root's
// velocity, then steps (stride_step). Only params' offset and lift fields are read.
stride_follow :: proc(self: ^Stride, params: LegParams, delta_time: f32, root: [3]f32) {
  root_velocity: [3]f32
  if self.time > 0 && delta_time > 0 do root_velocity = (root - self.last_root) / delta_time
  self.target = root + params.offset + root_velocity * params.lift_duration
  if self.time == 0 && delta_time > 0 {
    self.last_target = self.target
    self.foot = self.target
  }
  self.last_root = root
  stride_step(self, params, delta_time)
}

// stride_step moves the foot toward its target: planted, or lifting along a parabola during the
// cycle's lift_duration, landing on target.
stride_step :: proc(self: ^Stride, params: LegParams, delta_time: f32) {
  if params.lift_duration <= 0 {
    self.foot = self.target
    self.last_target = self.target
    return
  }
  min_step := linalg.length2(params.offset) * LEG_MIN_STEP_RATIO * LEG_MIN_STEP_RATIO
  if linalg.length2(self.target - self.last_target) <= min_step {
    self.time += delta_time
    self.foot = self.last_target
    return
  }
  prev_time := self.time
  self.time += delta_time
  if params.lift_frequency <= 0 {
    self.foot = self.target
    self.last_target = self.target
    return
  }
  phase := math.mod_f32(self.time + params.time_offset, params.lift_frequency)
  prev_phase := math.mod_f32(prev_time + params.time_offset, params.lift_frequency)
  lifting := phase < params.lift_duration
  was_lifting := prev_phase < params.lift_duration
  if lifting {
    t := phase / params.lift_duration
    // parabola: 0 at lift-off and landing, lift_height halfway
    self.foot = linalg.lerp(self.last_target, self.target, t) + {0, 4 * params.lift_height * t * (1 - t), 0}
  } else {
    self.foot = self.last_target
  }
  if was_lifting && !lifting {
    self.foot = self.target
    self.last_target = self.target
  }
}
