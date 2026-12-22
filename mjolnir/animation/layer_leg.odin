package animation

import "../kinematics"
import "core:math"
import "core:math/linalg"

// LegParams makes a leg step: its foot stays planted while the leg's root moves, then lifts
// and lands at a new spot ahead once per cycle. Its layer's bones are the leg, hip first,
// each bone the parent of the next (kinematics.bone_chain); joint limits come from bone_limits. Run one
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
// then arching up and ahead to a spot once per cycle, landing facing where the body will face. stride_follow steps it.
// `cycle` counts whole cycles the leg has run, so changing the cycle's length never moves where in it the foot is.
Stride :: struct {
  target:       [3]f32, // where the foot wants to be
  foot:         [3]f32, // where the foot is
  last_target:  [3]f32, // where the foot last landed
  last_root:    [3]f32,
  target_yaw:   f32, // the heading the foot wants to land with
  yaw:          f32, // the heading the foot has
  last_yaw:     f32, // the heading it last landed with
  last_heading: f32,
  cycle:        f32,
  time:         f32,
  step:         f32, // how far through its step the foot is: 0..1 lifting (touching down at 1), then 1..2 planted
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

// PLANTED is a Stride's step of a foot that is not stepping at all: standing on its spot.
PLANTED :: f32(2)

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
leg_apply :: proc(pose: kinematics.Pose, bones: []u32, state: []f32, params: LegParams, delta_time: f32, fresh: bool) {
  if len(bones) < 2 do return
  leg := leg_state(state)
  above := pose.parents[bones[0]]
  if fresh {
    leg^ = {target = params.offset, foot = params.offset, last_target = params.offset}
    rest := kinematics.pose_at_rest(pose)
    leg.rig = leg_measure(rest, bones, {}, params.ends)
    q := rest.rotations[above] if above >= 0 else linalg.QUATERNIONF32_IDENTITY
    leg.hip = {q.x, q.y, q.z, q.w}
  }
  root := pose.positions[bones[0]]
  stride_follow(&leg.stride, params, delta_time, kinematics.to_world(pose, root))
  turn := linalg.QUATERNIONF32_IDENTITY
  if above >= 0 do turn = pose.rotations[above] * linalg.quaternion_inverse(quaternion(x = leg.hip.x, y = leg.hip.y, z = leg.hip.z, w = leg.hip.w))
  leg_reach(pose, bones, leg.rig, kinematics.to_model(pose, leg.foot), params.swivel, turn)
}

// stride_follow retargets the foot from the leg root's world position and heading (yaw about +y), landing it where the
// root will be, and the offset turned as the root will have turned, halfway through the time the foot is planted: a
// planted foot passes the rest spot halfway through its stance in a straight walk and in a turn alike. Then it steps
// (stride_step). Only params' offset and lift fields are read.
stride_follow :: proc(self: ^Stride, params: LegParams, delta_time: f32, root: [3]f32, heading: f32 = 0) {
  velocity: [3]f32
  omega: f32
  if self.time > 0 && delta_time > 0 {
    velocity = (root - self.last_root) / delta_time
    omega = math.remainder(heading - self.last_heading, math.TAU) / delta_time
  }
  ahead := max(params.lift_frequency - params.lift_duration, 0) / 2
  turn := omega * ahead
  chord := linalg.quaternion_angle_axis(turn / 2, [3]f32{0, 1, 0})
  self.target = root + linalg.mul(chord, velocity) * ahead + linalg.mul(linalg.quaternion_angle_axis(turn, [3]f32{0, 1, 0}), params.offset)
  self.target_yaw = heading + turn
  if self.time == 0 && delta_time > 0 {
    self.last_target, self.foot = self.target, self.target
    self.last_yaw, self.yaw = self.target_yaw, self.target_yaw
  }
  self.last_root, self.last_heading = root, heading
  stride_step(self, params, delta_time)
}

// stride_step moves the foot toward its target: planted, or during the cycle's lift_duration rising straight up and
// arching ahead (its height a half sine, its way along the ground eased in and out) to land on the target. Its heading
// turns the same way.
stride_step :: proc(self: ^Stride, params: LegParams, delta_time: f32) {
  self.step = PLANTED
  if params.lift_duration <= 0 {
    self.foot, self.last_target = self.target, self.target
    self.yaw, self.last_yaw = self.target_yaw, self.target_yaw
    return
  }
  ahead := self.target - self.last_target
  ahead.y = 0
  reach := max(linalg.length(params.offset.xz), params.lift_height)
  self.time += delta_time
  if linalg.length2(ahead) <= reach * reach * LEG_MIN_STEP_RATIO * LEG_MIN_STEP_RATIO {
    self.cycle += delta_time / max(params.lift_frequency, 1e-6)
    self.foot, self.yaw = self.last_target, self.last_yaw
    return
  }
  if params.lift_frequency <= 0 {
    self.foot, self.last_target = self.target, self.target
    self.yaw, self.last_yaw = self.target_yaw, self.target_yaw
    return
  }
  before := math.mod_f32(self.cycle + params.time_offset / params.lift_frequency, 1)
  self.cycle += delta_time / params.lift_frequency
  after := math.mod_f32(self.cycle + params.time_offset / params.lift_frequency, 1)
  swing := params.lift_duration / params.lift_frequency
  lifting, was_lifting := after < swing, before < swing
  self.step = 1 + (after - swing) / max(1 - swing, 1e-6)
  if lifting {
    t := after / swing
    self.step = t
    eased := t * t * (3 - 2 * t)
    self.foot = linalg.lerp(self.last_target, self.target, eased) + {0, params.lift_height * math.sin(math.PI * t), 0}
    self.yaw = math.lerp(self.last_yaw, self.last_yaw + math.remainder(self.target_yaw - self.last_yaw, math.TAU), eased)
  } else {
    self.foot, self.yaw = self.last_target, self.last_yaw
  }
  if was_lifting && !lifting {
    self.foot, self.last_target = self.target, self.target
    self.yaw, self.last_yaw = self.target_yaw, self.target_yaw
  }
}
