package mech

import "core:math"

// Hand-keyed animation, stored as Blender stores it: a Clip is a set of curves over Blender frames, each curve a run of keys
// with handles, easing and cycling. Evaluation follows Blender's F-curve evaluation, so a clip plays as it did where it was keyed.

Interpolation :: enum u8 {
  CONSTANT,
  LINEAR,
  BEZIER,
  BACK,
  BOUNCE,
  CIRC,
  CUBIC,
  ELASTIC,
  EXPO,
  QUAD,
  QUART,
  QUINT,
  SINE,
}

Easing :: enum u8 {
  AUTO,
  IN,
  OUT,
  IN_OUT,
}

Handle :: enum u8 {
  FREE,
  AUTO,
  VECTOR,
  ALIGNED,
  AUTO_CLAMPED,
}

KeyKind :: enum u8 {
  KEYFRAME,
  BREAKDOWN,
  MOVING_HOLD,
  EXTREME,
  JITTER,
  GENERATED,
}

Extrapolation :: enum u8 {
  CONSTANT,
  LINEAR,
}

Smoothing :: enum u8 {
  NONE,
  CONT_ACCEL,
}

Cycle :: enum u8 {
  NONE,
  REPEAT,
  REPEAT_OFFSET,
  MIRROR,
}

// Component is the part of a frame's local transform a curve moves.
Component :: enum u8 {
  ROTATE_X,
  ROTATE_Y,
  ROTATE_Z,
  MOVE_X,
  MOVE_Y,
  MOVE_Z,
}

// Key is a keyframe at `frame` with `value`, its two handles (left, right) as (frame, value), and how the curve runs from it to
// the next key. The handle kinds and `kind` do not change the curve; they are kept so the clip edits back as it was.
Key :: struct {
  frame, value:            f32,
  left, right:             [2]f32,
  interpolation:           Interpolation,
  easing:                  Easing,
  back, amplitude, period: f32,
  handles:                 [2]Handle,
  kind:                    KeyKind,
}

// Curve moves `component` of the frame named `joint` by keys first..first+count of its clip, held before the first and after the
// last key by `extrapolation`, or repeated by the cycles: `before` and `after` the keys for that many `*_cycles` (0 is forever).
Curve :: struct {
  joint:                      string,
  component:                  Component,
  first, count:               i32,
  extrapolation:              Extrapolation,
  smoothing:                  Smoothing,
  before, after:              Cycle,
  before_cycles, after_cycles: i32,
}

// Clip is one animation: curves over frames of `fps / fps_base` a second, played over `range`.
Clip :: struct {
  name:          string,
  fps, fps_base: f32,
  range:         [2]f32,
  curves:        []Curve,
  keys:          []Key,
}

// curve_eval is curve `c` of `clip` at `frame`.
curve_eval :: proc(clip: Clip, c: Curve, frame: f32) -> f32 {
  keys := clip.keys[c.first:c.first + c.count]
  if len(keys) == 0 do return 0
  at, lift := cycled(keys, c, frame)
  return keys_eval(keys, c.extrapolation, at) + lift
}

// cycled is the frame a cycling curve reads its keys at, and how far its value is lifted there (a repeating offset climbs by
// the keys' rise every cycle).
@(private = "file")
cycled :: proc(keys: []Key, c: Curve, at: f32) -> (time, lift: f32) {
  first, last := keys[0], keys[len(keys) - 1]
  side: f32
  mode: Cycle
  cycles: i32
  origin: f32
  switch {
  case at < first.frame:
    side, mode, cycles, origin = -1, c.before, c.before_cycles, first.frame
  case at > last.frame:
    side, mode, cycles, origin = 1, c.after, c.after_cycles, last.frame
  }
  span := last.frame - first.frame
  if side == 0 || mode == .NONE || span == 0 do return at, 0
  turns := f64(side) * (f64(at) - f64(origin)) / f64(span)
  into := f32(math.mod(f64(at - origin), f64(span)))
  if cycles != 0 && turns > f64(cycles) do return at, 0
  if mode == .REPEAT_OFFSET {
    whole := math.floor((at - origin) / span) if side < 0 else math.ceil((at - origin) / span)
    lift = whole * (last.value - first.value)
  }
  time = first.frame + into
  switch {
  case into == 0:
    time = last.frame if side == 1 else first.frame
    if mode == .MIRROR && int(turns) % 2 != 0 do time = first.frame if side == 1 else last.frame
  case mode == .MIRROR && int(turns + 1) % 2 != 0:
    time = (first.frame if side < 0 else last.frame) - into
  }
  if time < first.frame do time += span
  return
}

@(private = "file")
keys_eval :: proc(keys: []Key, extend: Extrapolation, at: f32) -> f32 {
  last := len(keys) - 1
  switch {
  case at <= keys[0].frame:
    return extrapolated(keys, extend, at, 0, 1)
  case keys[last].frame <= at:
    return extrapolated(keys, extend, at, last, -1)
  }
  return interpolated(keys, at)
}

// extrapolated is the curve past its end key `end` (neighbour `dir` keys along): held, or continuing the slope it leaves with.
@(private = "file")
extrapolated :: proc(keys: []Key, extend: Extrapolation, at: f32, end, dir: int) -> f32 {
  e := keys[end]
  if e.interpolation == .CONSTANT || extend == .CONSTANT do return e.value
  if e.interpolation == .LINEAR {
    if len(keys) == 1 do return e.value
    n := keys[end + dir]
    run := n.frame - e.frame
    if run == 0 do return e.value
    return e.value - (n.value - e.value) / run * (e.frame - at)
  }
  h := e.left if dir > 0 else e.right
  run := e.frame - h.x
  if run == 0 do return e.value
  return e.value - (e.value - h.y) / run * (e.frame - at)
}

@(private = "file")
interpolated :: proc(keys: []Key, at: f32) -> f32 {
  i, exact := key_after(keys, at)
  next := keys[i]
  if exact do return next.value
  prev := keys[i - 1 if i > 0 else i]
  if abs(next.frame - at) < 1e-8 do return next.value
  if at < prev.frame || next.frame < at do return 0
  begin := prev.value
  change := next.value - prev.value
  duration := next.frame - prev.frame
  time := at - prev.frame
  if prev.interpolation == .CONSTANT || duration == 0 do return prev.value
  switch prev.interpolation {
  case .BEZIER:
    return bezier(prev, next, at)
  case .LINEAR:
    return change * time / duration + begin
  case .BACK, .BOUNCE, .CIRC, .CUBIC, .ELASTIC, .EXPO, .QUAD, .QUART, .QUINT, .SINE:
    return eased(prev, time, begin, change, duration)
  case .CONSTANT:
  }
  return prev.value
}

// key_after is the index of the first key at or past `frame`, and whether `frame` is on a key (within 0.0001).
@(private = "file")
key_after :: proc(keys: []Key, frame: f32) -> (index: int, exact: bool) {
  THRESHOLD :: 0.0001
  n := len(keys)
  if abs(frame - keys[0].frame) <= THRESHOLD do return 0, true
  if frame < keys[0].frame do return 0, false
  if abs(frame - keys[n - 1].frame) <= THRESHOLD do return n - 1, true
  if frame > keys[n - 1].frame do return n, false
  lo, hi := 0, n
  for lo <= hi {
    mid := lo + (hi - lo) / 2
    if abs(frame - keys[mid].frame) <= THRESHOLD do return mid, true
    if frame > keys[mid].frame do lo = mid + 1
    else do hi = mid - 1
  }
  return lo, false
}

// bezier is the cubic through `prev` and `next` and their handles at `at`: the handles are shortened so they never reach past
// the other key in time (the curve never runs back), then the curve parameter whose time is `at` is solved for.
@(private = "file")
bezier :: proc(prev, next: Key, at: f32) -> f32 {
  v1 := [2]f32{prev.frame, prev.value}
  v2 := prev.right
  v3 := next.left
  v4 := [2]f32{next.frame, next.value}
  if abs(v1.y - v4.y) < math.F32_EPSILON && abs(v2.y - v3.y) < math.F32_EPSILON && abs(v3.y - v4.y) < math.F32_EPSILON do return v1.y
  h1, h2 := v1 - v2, v4 - v3
  len1, len2 := abs(h1.x), abs(h2.x)
  span := v4.x - v1.x
  if len1 + len2 != 0 {
    if len1 > span do v2 = v1 - (span / len1) * h1
    if len2 > span do v3 = v4 - (span / len2) * h2
  }
  roots: [3]f32
  if cubic_roots(v1.x - at, 3 * (v2.x - v1.x), 3 * (v1.x - 2 * v2.x + v3.x), v4.x - v1.x + 3 * (v2.x - v3.x), &roots) == 0 do return 0
  t := roots[0]
  c1 := 3 * (v2.y - v1.y)
  c2 := 3 * (v1.y - 2 * v2.y + v3.y)
  c3 := v4.y - v1.y + 3 * (v2.y - v3.y)
  return v1.y + t * c1 + t * t * c2 + t * t * t * c3
}

// cubic_roots solves c0 + c1 t + c2 t² + c3 t³ = 0 for the roots t in 0..1, in `out`; how many it found.
@(private = "file")
cubic_roots :: proc(c0, c1, c2, c3: f32, out: ^[3]f32) -> int {
  SMALL :: -1.0e-10
  in_range :: proc(t: f32) -> bool {return t >= SMALL && t <= 1.000001}
  cbrt :: proc(x: f64) -> f64 {
    return 0 if x == 0 else (-math.exp(math.ln(-x) / 3) if x < 0 else math.exp(math.ln(x) / 3))
  }
  n := 0
  keep :: proc(out: ^[3]f32, n: ^int, t: f32) {
    out[n^] = t
    n^ += int(in_range(t))
  }
  C0, C1, C2, C3 := f64(c0), f64(c1), f64(c2), f64(c3)
  if C3 != 0 {
    a := C2 / C3 / 3
    b := C1 / C3
    c := C0 / C3
    p := b / 3 - a * a
    q := (2 * a * a * a - a * b + c) / 2
    d := q * q + p * p * p
    switch {
    case d > 0:
      t := math.sqrt(d)
      out[0] = f32(cbrt(-q + t) + cbrt(-q - t) - a)
      return int(in_range(out[0]))
    case d == 0:
      t := cbrt(-q)
      keep(out, &n, f32(2 * t - a))
      out[n] = f32(-t - a)
      return n + int(in_range(out[n]))
    }
    phi := math.acos(-q / math.sqrt(-(p * p * p)))
    t := math.sqrt(-p)
    cs := math.cos(phi / 3)
    sn := math.sqrt(3 - 3 * cs * cs)
    keep(out, &n, f32(2 * t * cs - a))
    keep(out, &n, f32(-t * (cs + sn) - a))
    out[n] = f32(-t * (cs - sn) - a)
    return n + int(in_range(out[n]))
  }
  if C2 != 0 {
    disc := C1 * C1 - 4 * C2 * C0
    switch {
    case disc > 0:
      s := math.sqrt(disc)
      keep(out, &n, f32((-C1 - s) / (2 * C2)))
      out[n] = f32((-C1 + s) / (2 * C2))
      return n + int(in_range(out[n]))
    case disc == 0:
      out[0] = f32(-C1 / (2 * C2))
      return int(in_range(out[0]))
    }
    return 0
  }
  if C1 != 0 {
    out[0] = f32(-C0 / C1)
    return int(in_range(out[0]))
  }
  if C0 == 0 {
    out[0] = 0
    return 1
  }
  return 0
}

@(private = "file")
Variant :: enum u8 {
  IN,
  OUT,
  IN_OUT,
}

// eased is the easing curve of key `k` `time` into its `duration`, from `begin` by `change`. Auto easing eases in, except
// the elastic, bounce and back curves, which ease out.
@(private = "file")
eased :: proc(k: Key, time, begin, change, duration: f32) -> f32 {
  auto := Variant.OUT if k.interpolation in EASES_OUT else Variant.IN
  v := auto
  #partial switch k.easing {
  case .IN:
    v = .IN
  case .OUT:
    v = .OUT
  case .IN_OUT:
    v = .IN_OUT
  }
  t, b, c, d := time, begin, change, duration
  #partial switch k.interpolation {
  case .BACK:
    return back(v, t, b, c, d, k.back)
  case .BOUNCE:
    return bounce(v, t, b, c, d)
  case .CIRC:
    return circ(v, t, b, c, d)
  case .CUBIC:
    return polynomial(v, 3, t, b, c, d)
  case .ELASTIC:
    return elastic(v, t, b, c, d, k.amplitude, k.period)
  case .EXPO:
    return expo(v, t, b, c, d)
  case .QUAD:
    return polynomial(v, 2, t, b, c, d)
  case .QUART:
    return polynomial(v, 4, t, b, c, d)
  case .QUINT:
    return polynomial(v, 5, t, b, c, d)
  case .SINE:
    return sine(v, t, b, c, d)
  }
  return begin
}

@(private = "file")
EASES_OUT :: bit_set[Interpolation]{.BACK, .BOUNCE, .ELASTIC}

// polynomial eases by t^n: in is t^n, out its mirror, in_out the two joined at the middle.
@(private = "file")
polynomial :: proc(v: Variant, n: int, time, begin, change, duration: f32) -> f32 {
  power :: proc(x: f32, n: int) -> f32 {
    r := f32(1)
    for _ in 0 ..< n do r *= x
    return r
  }
  even := n % 2 == 0
  switch v {
  case .IN:
    return change * power(time / duration, n) + begin
  case .OUT:
    p := power(time / duration - 1, n)
    return -change * (p - 1) + begin if even else change * (p + 1) + begin
  case .IN_OUT:
    h := time / (duration / 2)
    if h < 1 do return change / 2 * power(h, n) + begin
    p := power(h - 2, n)
    return -change / 2 * (p - 2) + begin if even else change / 2 * (p + 2) + begin
  }
  return begin
}

@(private = "file")
sine :: proc(v: Variant, time, begin, change, duration: f32) -> f32 {
  switch v {
  case .IN:
    return -change * math.cos(time / duration * (math.PI / 2)) + change + begin
  case .OUT:
    return change * math.sin(time / duration * (math.PI / 2)) + begin
  case .IN_OUT:
    return -change / 2 * (math.cos(math.PI * time / duration) - 1) + begin
  }
  return begin
}

@(private = "file")
circ :: proc(v: Variant, time, begin, change, duration: f32) -> f32 {
  switch v {
  case .IN:
    t := time / duration
    return -change * (math.sqrt(1 - t * t) - 1) + begin
  case .OUT:
    t := time / duration - 1
    return change * math.sqrt(1 - t * t) + begin
  case .IN_OUT:
    t := time / (duration / 2)
    if t < 1 do return -change / 2 * (math.sqrt(1 - t * t) - 1) + begin
    t -= 2
    return change / 2 * (math.sqrt(1 - t * t) + 1) + begin
  }
  return begin
}

@(private = "file")
back :: proc(v: Variant, time, begin, change, duration, overshoot: f32) -> f32 {
  switch v {
  case .IN:
    t := time / duration
    return change * t * t * ((overshoot + 1) * t - overshoot) + begin
  case .OUT:
    t := time / duration - 1
    return change * (t * t * ((overshoot + 1) * t + overshoot) + 1) + begin
  case .IN_OUT:
    o := overshoot * 1.525
    t := time / (duration / 2)
    if t < 1 do return change / 2 * (t * t * ((o + 1) * t - o)) + begin
    t -= 2
    return change / 2 * (t * t * ((o + 1) * t + o) + 2) + begin
  }
  return begin
}

@(private = "file")
bounce :: proc(v: Variant, time, begin, change, duration: f32) -> f32 {
  out :: proc(time, begin, change, duration: f32) -> f32 {
    t := time / duration
    switch {
    case t < 1 / 2.75:
      return change * (7.5625 * t * t) + begin
    case t < 2 / 2.75:
      t -= 1.5 / 2.75
      return change * (7.5625 * t * t + 0.75) + begin
    case t < 2.5 / 2.75:
      t -= 2.25 / 2.75
      return change * (7.5625 * t * t + 0.9375) + begin
    }
    t -= 2.625 / 2.75
    return change * (7.5625 * t * t + 0.984375) + begin
  }
  in_ :: proc(time, begin, change, duration: f32) -> f32 {
    return change - out(duration - time, 0, change, duration) + begin
  }
  switch v {
  case .IN:
    return in_(time, begin, change, duration)
  case .OUT:
    return out(time, begin, change, duration)
  case .IN_OUT:
    if time < duration / 2 do return in_(time * 2, 0, change, duration) * 0.5 + begin
    return out(time * 2 - duration, 0, change, duration) * 0.5 + change * 0.5 + begin
  }
  return begin
}

@(private = "file")
EXPO_MIN :: f32(0.0009765625)

@(private = "file")
expo :: proc(v: Variant, time, begin, change, duration: f32) -> f32 {
  scale := 1 / (1 - EXPO_MIN)
  switch v {
  case .IN:
    if time == 0 do return begin
    return change * (math.pow(f32(2), 10 * (time / duration - 1)) - EXPO_MIN) * scale + begin
  case .OUT:
    if time == 0 do return begin
    return change * (1 - (math.pow(f32(2), -10 * time / duration) - EXPO_MIN) * scale) + begin
  case .IN_OUT:
    half := duration / 2
    if time <= half do return expo(.IN, time, begin, change / 2, half)
    return expo(.OUT, time - half, begin + change / 2, change / 2, half)
  }
  return begin
}

// elastic is a spring: a sine of `period` swelling to `amplitude` (0 for the change itself); where the amplitude is less
// than the change the swing is blended in near the crossing so it does not fall off sharply.
@(private = "file")
elastic :: proc(v: Variant, time, begin, change, duration, amplitude, period: f32) -> f32 {
  blend :: proc(time, change, duration, amplitude, s, f: f32) -> f32 {
    if change == 0 do return f
    t := abs(s)
    out := f * amplitude / abs(change) if amplitude != 0 else 0
    if abs(time * duration) < t {
      l := abs(time * duration) / t
      out = out * l + (1 - l)
    }
    return out
  }
  if time == 0 do return begin
  amp, per := amplitude, period
  f := f32(1)
  at: f32
  switch v {
  case .IN:
    at = time / duration
    if at == 1 do return begin + change
    at -= 1
    if per == 0 do per = duration * 0.3
  case .OUT:
    at = time / duration
    if at == 1 do return begin + change
    at = -at
    if per == 0 do per = duration * 0.3
  case .IN_OUT:
    at = time / (duration / 2)
    if at == 2 do return begin + change
    at -= 1
    if per == 0 do per = duration * (0.3 * 1.5)
  }
  s: f32
  if amp == 0 || amp < abs(change) {
    s = per / 4
    f = blend(at, change, duration, amp, s, f)
    amp = change
  } else {
    s = per / (2 * math.PI) * math.asin(change / amp)
  }
  swing := amp * math.pow(f32(2), 10 * at) * math.sin((at * duration - s) * (2 * math.PI) / per)
  switch v {
  case .IN:
    return -f * swing + begin
  case .OUT:
    return f * swing + change + begin
  case .IN_OUT:
    if at < 0 do return -0.5 * f * swing + begin
    at = -at
    swing = amp * math.pow(f32(2), 10 * at) * math.sin((at * duration - s) * (2 * math.PI) / per)
    return 0.5 * f * swing + change + begin
  }
  return begin
}
