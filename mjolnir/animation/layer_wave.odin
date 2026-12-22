package animation

import "../kinematics"
import "core:math"
import "core:math/linalg"

// WaveParams sways a chain in a travelling wave, with nothing authored: a snake's slither, a
// dragon's body, a banner, a tail swishing. Link k of the layer's bones (head first) turns
// about its own `axis` by angle·sin(2π(waves·k/n − speed·t)) on top of the layers below, and
// about its length (Y) by `twist` the same way a quarter wave later.
WaveParams :: struct {
  angle: f32, // radians each link turns at most
  waves: f32, // waves along the whole chain
  speed: f32, // waves per second running from head to tip
  twist: f32, // radians each link rolls at most
  axis:  [3]f32, // the bend axis in each bone's frame; zero = X
}

// make_wave_layer is the CustomParams that run `p`: layer_create it with the chain's bones, head first.
make_wave_layer :: proc(p: WaveParams) -> CustomParams {
  return {apply = wave_apply, values = {p.angle, p.waves, p.speed, p.twist, p.axis.x, p.axis.y, p.axis.z, 0}, state = 1}
}

// wave_turn is how far link k of n turns at time t: its bend angle and its roll.
wave_turn :: proc(p: WaveParams, k, n: int, t: f32) -> (bend, roll: f32) {
  phase := math.TAU * (p.waves * f32(k) / f32(max(n, 1)) - p.speed * t)
  return p.angle * math.sin(phase), p.twist * math.cos(phase)
}

// wave_apply is a CustomApply whose values are a WaveParams (angle, waves, speed, twist, axis) and
// whose one float of state is the clock.
wave_apply :: proc(pose: kinematics.Pose, bones: []u32, state: []f32, values: [8]f32, delta_time: f32, fresh: bool) {
  p := WaveParams{values[0], values[1], values[2], values[3], {values[4], values[5], values[6]}}
  if fresh do state[0] = 0
  state[0] += delta_time
  axis := linalg.normalize0(p.axis)
  if axis == {} do axis = {1, 0, 0}
  for b, k in bones {
    bend, roll := wave_turn(p, k, len(bones), state[0])
    turn := linalg.quaternion_angle_axis_f32(bend, axis) * linalg.quaternion_angle_axis_f32(roll, {0, 1, 0})
    pose.local[b].rotation = linalg.normalize(pose.local[b].rotation * turn)
    kinematics.compose_bone(pose, b)
  }
}
