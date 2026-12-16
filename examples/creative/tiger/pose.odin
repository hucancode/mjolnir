package main

import "core:log"
import "core:math"
import "core:slice"
import "core:strings"

Target :: struct {
  value:  int,
  amount: f32,
  delay:  f32,
}

by_targets :: proc(m: Mech, by: []Amount, out: ^[dynamic]Target) {
  for a in by {
    found := channels_named(m, a.name)
    if len(found) == 0 do log.warnf("mech: no channel %q", a.name)
    for i in found {
      c := m.channels[i]
      switch c.count {
      case 1:
        append(out, Target{c.first, a.value.x, 0})
      case 2:
        append(out, Target{c.first, a.value.x, 0}, Target{c.first + 1, a.value.z, 0})
      case 3:
        for x, k in a.value do append(out, Target{c.first + k, x, 0})
      }
    }
  }
}

channels_named :: proc(m: Mech, name: string) -> []int {
  out := make([dynamic]int, context.temp_allocator)
  if c, ok := channel_index(m, name); ok {
    append(&out, c)
    return out[:]
  }
  dot := strings.last_index_byte(name, '.')
  if dot < 0 do return nil
  for c, i in m.channels {
    at := strings.last_index_byte(c.name, '.')
    if at < 0 || c.name[at:] != name[dot:] do continue
    place := c.name[:at]
    for len(place) > dot {
      cut := strings.last_index_byte(place, '_')
      if cut < 0 || !numbered(place[cut + 1:]) do break
      place = place[:cut]
    }
    if place == name[:dot] do append(&out, i)
  }
  return out[:]
}

numbered :: proc(s: string) -> bool {
  for r in s do if r < '0' || r > '9' do return false
  return len(s) > 0
}

move_targets :: proc(m: Mech, mv: Move, out: ^[dynamic]Target) {
  first := len(out)
  by_targets(m, mv.by, out)
  used := make([dynamic]int, context.temp_allocator)
  for t in out[first:] do append(&used, value_channel(m, t.value))
  slice.sort(used[:])
  channels := slice.unique(used[:])
  ramp := mv.ramp if mv.ramp != {} else {1, 1}
  for &t in out[first:] {
    c := value_channel(m, t.value)
    k, _ := slice.binary_search(channels, c)
    u := f32(k) / f32(len(channels) - 1) if len(channels) > 1 else 0
    t.amount *= math.lerp(ramp[0], ramp[1], u)
  }
  if mv.twin != .NONE {
    last := len(out)
    for k in first ..< last {
      t := out[k]
      if twin := m.twins[t.value]; twin >= 0 do append(out, Target{twin, t.amount, 0})
    }
  }
}

stance_values :: proc(m: Mech, model: Model, allocator := context.temp_allocator) -> []f32 {
  out := make([]f32, m.body.values, allocator)
  targets := make([dynamic]Target, context.temp_allocator)
  for mv in model.pose do move_targets(m, mv, &targets)
  for t in targets do out[t.value] += t.amount
  return out
}
