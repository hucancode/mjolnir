package mech

import "core:log"

// stance_values is the pose a body holds before anything moves it: `pose`, each channel's values added to its own.
stance_values :: proc(body: Body, pose: []Amount, allocator := context.temp_allocator) -> []f32 {
  out := make([]f32, body.rig.values, allocator)
  for a in pose {
    c, ok := channel_index(body, a.name)
    if !ok {
      log.warnf("mech: no channel %q", a.name)
      continue
    }
    ch := body.channels[c]
    for v, k in a.values[:min(len(a.values), ch.count)] do out[ch.first + k] += v
  }
  return out
}
