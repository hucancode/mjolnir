package mech

// Play is a clip in a mix: clip `clip` of the rig (its curves bound by `bindings`, clip_bind) played `seconds` in, taking
// `weight` of the pose. An additive play adds how far it has moved from its first frame instead of taking a share.
Play :: struct {
  clip:     int,
  bindings: []i32,
  seconds:  f32,
  weight:   f32,
  loop:     bool,
  additive: bool,
}

// mix poses `values` from `plays`: each channel the weighted mean of the plays that key it, eased from its base while
// their weights add to less than 1, then every additive play's motion added on top. Channels no play keys keep their
// base. Cycles that should step together play at one phase: seconds = phase · clip_length.
mix :: proc(rig: Rig, plays: []Play, values: []f32) {
  sums := make([]f32, len(values), context.temp_allocator)
  weights := make([]f32, len(values), context.temp_allocator)
  sample := make([]f32, len(values), context.temp_allocator)
  for c, i in rig.channels do values[i] = c.base
  for p in plays do if !p.additive && p.weight > 0 {
    clip := rig.clips[p.clip]
    clip_sample(clip, p.bindings, p.seconds, sample, p.loop)
    for b in p.bindings do if b >= 0 {
      sums[b] += sample[b] * p.weight
      weights[b] += p.weight
    }
  }
  for w, i in weights do if w > 0 do values[i] += (sums[i] / w - values[i]) * min(w, 1)
  for p in plays do if p.additive && p.weight != 0 {
    clip := rig.clips[p.clip]
    for c, k in clip.curves do if b := p.bindings[k]; b >= 0 {
      values[b] += (curve_eval(clip, c, clip_frame(clip, p.seconds, p.loop)) - curve_eval(clip, c, clip.range[0])) * p.weight
    }
  }
}
