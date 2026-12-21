package mech

import "core:math"

// clip_length is how long `clip` plays, in seconds.
clip_length :: proc(clip: Clip) -> f32 {
  return (clip.range[1] - clip.range[0]) * clip.fps_base / clip.fps
}

// clip_frame is the frame of `clip` played `seconds` in: a looping clip repeats over its range, another holds its
// first and last frame.
clip_frame :: proc(clip: Clip, seconds: f32, loop: bool) -> f32 {
  length := clip.range[1] - clip.range[0]
  into := seconds * clip.fps / clip.fps_base
  into = math.mod(into, length) if loop && length > 0 else clamp(into, 0, length)
  if into < 0 do into += length
  return clip.range[0] + into
}

// clip_sample writes `clip` at `seconds` into the slots it has curves for and leaves the
// rest as they are.
clip_sample :: proc(clip: Clip, seconds: f32, values: []f32, loop := true) {
  frame := clip_frame(clip, seconds, loop)
  for c in clip.curves do if c.slot >= 0 do values[c.slot] = curve_eval(clip, c, frame)
}

// clip_travel is how far `clip` moves slot `slot` from `from` to `to` seconds in, counting every whole loop it plays
// on the way: the root motion of a looping cycle keyed in place but for its root.
clip_travel :: proc(clip: Clip, slot: int, from, to: f32, loop := true) -> f32 {
  for c in clip.curves do if int(c.slot) == slot {
    at :: proc(clip: Clip, c: Curve, seconds: f32, loop: bool) -> f32 {return curve_eval(clip, c, clip_frame(clip, seconds, loop))}
    moved := at(clip, c, to, loop) - at(clip, c, from, loop)
    length := clip_length(clip)
    if !loop || length <= 0 do return moved
    loops := math.floor(to / length) - math.floor(from / length)
    return moved + loops * (curve_eval(clip, c, clip.range[1]) - curve_eval(clip, c, clip.range[0]))
  }
  return 0
}
