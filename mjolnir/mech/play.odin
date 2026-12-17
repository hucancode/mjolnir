package mech

import "core:log"
import "core:math"

// clip_bind is, per curve of `clip`, the channel of `rig` it sets: the one moving the bone the curve names on the curve's
// axis, -1 when the rig has none. Free the result with delete.
clip_bind :: proc(rig: Rig, clip: Clip, allocator := context.allocator) -> []i32 {
  out := make([]i32, len(clip.curves), allocator)
  for c, i in clip.curves {
    out[i] = -1
    bone, found := bone_find(rig, c.bone)
    channel, moves := channel_find(rig, bone, c.axis)
    if !found || !moves {
      log.warnf("mech: clip %q moves %q on %v, which the rig has no channel for", clip.name, c.bone, c.axis)
      continue
    }
    out[i] = i32(channel)
  }
  return out
}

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

// clip_sample writes `clip` at `seconds` into the channels it has curves for (`bindings`, clip_bind) and leaves the
// rest as they are.
clip_sample :: proc(clip: Clip, bindings: []i32, seconds: f32, values: []f32, loop := true) {
  frame := clip_frame(clip, seconds, loop)
  for c, i in clip.curves do if bindings[i] >= 0 do values[bindings[i]] = curve_eval(clip, c, frame)
}

// clip_travel is how far `clip` moves channel `channel` from `from` to `to` seconds in, counting every whole loop it plays
// on the way: the root motion of a looping cycle keyed in place but for its root.
clip_travel :: proc(clip: Clip, bindings: []i32, channel: int, from, to: f32, loop := true) -> f32 {
  for c, i in clip.curves do if int(bindings[i]) == channel {
    at :: proc(clip: Clip, c: Curve, seconds: f32, loop: bool) -> f32 {return curve_eval(clip, c, clip_frame(clip, seconds, loop))}
    moved := at(clip, c, to, loop) - at(clip, c, from, loop)
    length := clip_length(clip)
    if !loop || length <= 0 do return moved
    loops := math.floor(to / length) - math.floor(from / length)
    return moved + loops * (curve_eval(clip, c, clip.range[1]) - curve_eval(clip, c, clip.range[0]))
  }
  return 0
}
