package mech

// Play is a clip in a mix: clip `clip` of the rig played `seconds` in, taking
// `weight` of the pose. An additive play adds how far it has moved from its first frame instead of taking a share.
Play :: struct {
  clip:     int,
  seconds:  f32,
  weight:   f32,
  loop:     bool,
  additive: bool,
}

// mix poses `values` from `plays`: each slot the weighted mean of the plays that key it, eased from its base while
// their weights add to less than 1, then every additive play's motion added on top. Slots no play keys keep their
// base. Cycles that should step together play at one phase: seconds = phase · clip_length.
mix :: proc(rig: Rig, plays: []Play, values: []f32) {
  sums := make([]f32, len(values), context.temp_allocator)
  weights := make([]f32, len(values), context.temp_allocator)
  sample := make([]f32, len(values), context.temp_allocator)
  rig_reset(rig, values)
  for p in plays do if !p.additive && p.weight > 0 {
    clip := rig.clips[p.clip]
    clip_sample(clip, p.seconds, sample, p.loop)
    for c in clip.curves do if c.slot >= 0 {
      sums[c.slot] += sample[c.slot] * p.weight
      weights[c.slot] += p.weight
    }
  }
  for w, i in weights do if w > 0 do values[i] += (sums[i] / w - values[i]) * min(w, 1)
  for p in plays do if p.additive && p.weight != 0 {
    clip := rig.clips[p.clip]
    for c in clip.curves do if c.slot >= 0 {
      values[c.slot] += (curve_eval(clip, c, clip_frame(clip, p.seconds, p.loop)) - curve_eval(clip, c, clip.range[0])) * p.weight
    }
  }
}
