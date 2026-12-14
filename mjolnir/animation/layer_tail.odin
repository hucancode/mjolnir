package animation

import "core:math"
import "core:math/linalg"

// TailParams makes a chain lag behind its parent like a tail on a spring. Its layer's bones
// are the chain, head first (bone_chain_down; reverse it when the rig's root is the tip).
TailParams :: struct {
  stiffness: f32, // 0..1: higher catches up and oscillates faster
  damping:   f32, // damping ratio: 1 = critical (no overshoot), 0 = undamped, >1 overdamped
  stretch:   bool, // bones may stretch (pure spring); false = rigid hinge chain
}

// A tail bone's state, world space: where its root lags to and how fast it moves.
@(private = "file")
TailBone :: struct {
  position, velocity: [3]f32,
}

@(private)
TAIL_STATE :: size_of(TailBone) / size_of(f32)

// Spring stiffness at stiffness = 1.
@(private = "file")
TAIL_MAX_STIFFNESS :: f32(200.0)

// Largest step the tail spring integrates at once; longer frames are clamped
// so the explicit integration stays stable after a hitch.
@(private = "file")
TAIL_MAX_STEP :: f32(1.0 / 30.0)

// Each child bone's world position springs toward where it rests on its parent as posed (its offset in the
// parent's frame, carried by the lagged parent); bones then turn as their next link moved. State is world space so
// moving the rig and turning its bones both drag it. A chain may skip bones between its links and need not point its
// bones' +y down the chain.
@(private)
tail_apply :: proc(pose: Pose, bones: []u32, state: []f32, params: TailParams, delta_time: f32, fresh: bool) {
  n := len(bones)
  if n < 2 do return
  tail := ([^]TailBone)(raw_data(state))[:n]
  dt := min(delta_time, TAIL_MAX_STEP)
  stiffness := TAIL_MAX_STIFFNESS * clamp(params.stiffness, 0.0, 1.0)
  damping := 2.0 * math.sqrt(stiffness) * params.damping
  // each link's posed offset on the one before, in that one's frame
  offsets := make([][3]f32, n, context.temp_allocator)
  for i in 1 ..< n {
    parent := bones[i - 1]
    offsets[i] = linalg.mul(linalg.quaternion_inverse(pose.rotations[parent]), pose.positions[bones[i]] - pose.positions[parent])
  }
  for i in 1 ..< n {
    bone, parent := bones[i], bones[i - 1]
    s := &tail[i]
    offset := linalg.mul(pose.rotations[parent], offsets[i])
    parent_world := to_world(pose, pose.positions[parent])
    rest_world := to_world(pose, pose.positions[parent] + offset)
    if fresh do s.position = rest_world
    s.velocity += ((rest_world - s.position) * stiffness - s.velocity * damping) * dt
    s.position += s.velocity * dt
    if !params.stretch {
      delta := s.position - parent_world
      length := linalg.length(rest_world - parent_world)
      if d := linalg.length(delta); d > 0.001 {
        radial := delta / d
        s.position = parent_world + radial * length
        // drop the radial velocity so the spring does not fight the constraint each frame
        s.velocity -= radial * linalg.dot(s.velocity, radial)
      }
    }
    pose.positions[bone] = to_model(pose, s.position)
  }
  // a link turns as far as its next one swung round it; the last turns with the one before
  turn := linalg.QUATERNIONF32_IDENTITY
  for i in 0 ..< n - 1 {
    b := bones[i]
    was := linalg.mul(pose.rotations[b], offsets[i + 1])
    now := pose.positions[bones[i + 1]] - pose.positions[b]
    turn = linalg.QUATERNIONF32_IDENTITY
    if linalg.length2(was) > 1e-12 && linalg.length2(now) > 1e-12 do turn = linalg.quaternion_between_two_vector3(linalg.normalize(was), linalg.normalize(now))
    pose.rotations[b] = turn * pose.rotations[b]
  }
  pose.rotations[bones[n - 1]] = turn * pose.rotations[bones[n - 1]]
}
