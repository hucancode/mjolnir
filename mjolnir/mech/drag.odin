package mech

import "core:math/linalg"

// Drag is follow-through with nothing authored: a joint value pulled behind the body's own motion,
// a tail swinging out of a turn and a streamer trailing a dive. The root turning at ω and speeding
// up by a (both root space) pulls value `value` toward
//   -gain · dot(axis, ω + cross(arm, a))
// where axis is the joint's turn axis and arm reaches from it to what it carries, both root space
// at rest: the turn is resisted and the swung mass lags. A damped spring (stiffness, damping) chases
// that pull, so a soft link far down a chain whips after a stiff one near the body.
//
// A drag with a `source` is pulled by the turning of another joint's value instead: a swung arm recoils the spine,
//   -gain · d(source)/dt
// the push of what turns on what it hangs from.
Drag :: struct {
  value:              i32,
  axis, arm:          [3]f32,
  gain:               f32,
  stiffness, damping: f32,
  source:             i32,
}

// DragState is a drag's spring: how far it has pulled its value, and how fast; and, for a drag with a `source`, what
// the source's value was the last two ticks it was seen (drag_seen).
DragState :: struct {
  offset, speed: f32,
  seen, latest:  f32,
  primed:        bool,
}

// drag_chain adds a Drag for every turning value of frames `chain` (head first, each the parent of
// the next): pulled `gain`, its spring `stiffness` near the body down to stiffness·`soften` at the
// tip. `rest` are the frames at rest (frames_world of a zero pose under the identity).
drag_chain :: proc(drags: ^[dynamic]Drag, rig: Rig, rest: []Mat, chain: []int, gain, stiffness, damping: f32, soften: f32 = 0.5) {
  for i, k in chain {
    f := rig.frames[i]
    if f.kind == .SLIDE || f.kind == .FIXED do continue
    tip := mat_position(rest[chain[k + 1]]) if k + 1 < len(chain) else mat_position(rest[i]) + mat_vector(rest[i], {0, 1, 0})
    parent := rest[f.parent] if f.parent >= 0 else Mat(1)
    u := f32(k) / f32(max(len(chain) - 1, 1))
    for v in 0 ..< KIND_VALUES[f.kind] {
      append(drags, Drag{
        value     = f.first + i32(v),
        axis      = linalg.normalize0(mat_vector(parent, frame_axis(f, v))),
        arm       = tip - mat_position(rest[i]),
        gain      = gain,
        stiffness = stiffness * (1 + (soften - 1) * u),
        damping   = damping,
        source    = -1,
      })
    }
  }
}

// drag_recoil adds, for every turning value of frames `chain` (as drag_chain), a Drag pulled by the turning of each
// value of frame `source`: `gain` radians per radian it turns, signed by how far the two axes line up at rest.
drag_recoil :: proc(drags: ^[dynamic]Drag, rig: Rig, rest: []Mat, chain: []int, source: int, gain, stiffness, damping: f32, soften: f32 = 0.5) {
  from := rig.frames[source]
  held := make([dynamic]Drag, context.temp_allocator)
  drag_chain(&held, rig, rest, chain, gain, stiffness, damping, soften)
  parent := rest[from.parent] if from.parent >= 0 else Mat(1)
  for d in held {
    for v in 0 ..< KIND_VALUES[from.kind] {
      line := linalg.dot(d.axis, linalg.normalize0(mat_vector(parent, frame_axis(from, v))))
      if abs(line) < 1e-3 do continue
      append(drags, Drag{value = d.value, gain = gain * line * from.turn[v], stiffness = d.stiffness, damping = damping, source = from.first + i32(v)})
    }
  }
}

// drag_seen records the source values of the drags as the tick ended (the gait posed the legs), for the next drag_step:
// a swung leg recoils the spine the tick after.
drag_seen :: proc(drags: []Drag, state: []DragState, values: []f32) {
  for d, i in drags do if d.source >= 0 {
    s := &state[i]
    s.seen = s.latest if s.primed else values[d.source]
    s.latest, s.primed = values[d.source], true
  }
}

// drag_step springs every drag toward its pull by the root's turn `omega` and speeding up `accel`
// (root space) over dt, and adds what it pulled to `values`.
drag_step :: proc(drags: []Drag, state: []DragState, omega, accel: [3]f32, dt: f32, values: []f32) {
  for d, i in drags {
    s := &state[i]
    pull := -d.gain * linalg.dot(d.axis, omega + linalg.cross(d.arm, accel))
    if d.source >= 0 {
      pull = -d.gain * (s.latest - s.seen) / max(dt, 1e-4)
    }
    s.speed += (d.stiffness * (pull - s.offset) - d.damping * s.speed) * dt
    s.offset += s.speed * dt
    values[d.value] += s.offset
  }
}
