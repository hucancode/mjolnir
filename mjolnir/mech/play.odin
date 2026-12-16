package mech

import "core:log"
import "core:math"

// Binding is where a curve writes in a pose: value `value` (-1 when the body has nothing it moves), the curve's number times `factor`.
Binding :: struct {
  value:  int,
  factor: f32,
}

// clip_bind resolves every curve of `clip` against the frames of `body`: a curve moves the frame it names by the component the frame turns or
// slides on. Free the result with delete.
clip_bind :: proc(body: Body, clip: Clip, allocator := context.allocator) -> []Binding {
  out := make([]Binding, len(clip.curves), allocator)
  for c, i in clip.curves {
    out[i] = {-1, 0}
    at, found := frame_index(body, c.joint)
    if !found {
      log.warnf("mech: clip %q moves %q, which the body has no frame for", clip.name, c.joint)
      continue
    }
    f := body.rig.frames[at]
    k, ok := component_value(f.kind, c.component)
    if !ok {
      log.warnf("mech: clip %q moves %q by %v, which that frame does not", clip.name, c.joint, c.component)
      continue
    }
    out[i] = {int(f.first) + k, f.turn[k]}
  }
  return out
}

@(private = "file")
component_value :: proc(kind: Kind, c: Component) -> (k: int, ok: bool) {
  switch kind {
  case .PIN:
    return 0, c == .ROTATE_X
  case .SPIN:
    return 0, c == .ROTATE_Y
  case .BALL:
    return int(c), c <= .ROTATE_Z
  case .SLIDE:
    return int(c) - int(Component.MOVE_X), c >= .MOVE_X
  case .FIXED:
  }
  return 0, false
}

// clip_sample writes `clip` at `seconds` into the values it has curves for (`bindings`, clip_bind) and leaves the rest as they are. A
// looping clip repeats over its range; otherwise it holds its first and last frame.
clip_sample :: proc(clip: Clip, bindings: []Binding, seconds: f32, values: []f32, loop := true) {
  length := clip.range[1] - clip.range[0]
  into := seconds * clip.fps / clip.fps_base
  into = math.mod(into, length) if loop && length > 0 else clamp(into, 0, length)
  frame := clip.range[0] + into
  for c, i in clip.curves {
    b := bindings[i]
    if b.value >= 0 do values[b.value] = curve_eval(clip, c, frame) * b.factor
  }
}
