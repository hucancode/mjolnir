package design

import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:strings"
import "../../../mjolnir/mech"

// place_find is the place of instance `inst` that goes with place `from`: on its side, and in its row and copy if it
// has them, else the first of that instance on its side.
@(private)
place_find :: proc(model: Model, places: []Place, from: int, inst: string) -> int {
  here := places[from]
  best := -1
  for p, i in places {
    if model.assembly[p.inst].name != inst || p.side != here.side && p.side != .NONE && here.side != .NONE do continue
    if p.row == here.row && p.copy == here.copy do return i
    if best < 0 || p.row == here.row && places[best].row != here.row do best = i
  }
  return best
}

// channel_of is the channel run `ref` (an `instance.channel`) names for place `from`.
@(private)
channel_of :: proc(m: Body, model: Model, places: []Place, from: int, ref: string) -> (c: Channel, ok: bool) {
  dot := strings.index_byte(ref, '.')
  if dot < 0 do return {}, false
  at := place_find(model, places, from, ref[:dot])
  if at < 0 do return {}, false
  return channel_find(m, fmt.tprint(place_name(model, places[at]), ref[dot:], sep = ""))
}

// value_of is channel `component` of `ref` as place `from` sees it.
@(private)
value_of :: proc(m: Body, model: Model, places: []Place, from: int, ref: string, component := 0) -> (at: int, ok: bool) {
  c := channel_of(m, model, places, from, ref) or_return
  return c.first + component, component < c.count
}

// rigging_add adds the props of every place as control bones on its part (`frames`), then its drives as drivers. A
// drive reads and sets the design's own values, so on a mirrored side whose channels turn the other way each variable
// is read turned and the result set turned; `copy` and `copies` are the numbers of the place.
@(private)
rigging_add :: proc(m: ^Body, model: Model, places: []Place, frames: []Mount) {
  for p, i in places {
    inst := model.assembly[p.inst]
    name := place_name(model, p)
    for prop in inst.rig.props {
      control := fmt.aprint(name, ".", prop.name, sep = "")
      place := frames[i].place
      bone := mech.rig_bone(&m.rig, control, frames[i].bone, linalg.matrix4_from_trs_f32(place.position, place.rotation, 1))
      append(&m.channels, Channel{strings.clone(control), mech.rig_channel(&m.rig, bone, .ROTATE_X, base = prop.value), 1})
      append(&m.turns, 1)
    }
  }
  for p, i in places {
    inst := model.assembly[p.inst]
    name := place_name(model, p)
    for d in inst.rig.drives {
      target, ok := value_of(m^, model, places, i, d.target, d.index)
      if !ok {
        log.warnf("mech: %s: drive of %q, which is not a value", name, d.target)
        continue
      }
      expression := words_replace(d.expression, {"copy", "copies"}, {fmt.tprint(p.copy), fmt.tprint(max(inst.repeat, 1))})
      vars := make([dynamic]mech.Var, context.temp_allocator)
      for v in d.vars {
        at, found := value_of(m^, model, places, i, v.value, v.component)
        if !found {
          log.warnf("mech: %s: drive of %q reads %q, which is not a value", name, d.target, v.value)
          ok = false
          continue
        }
        append(&vars, mech.Var{strings.clone(v.name), i32(at)})
        if m.turns[at] < 0 do expression = words_replace(expression, {v.name}, {fmt.tprintf("(-%s)", v.name)})
      }
      if !ok do continue
      if m.turns[target] < 0 do expression = fmt.tprintf("-(%s)", expression)
      mech.rig_driver(&m.rig, target, strings.clone(expression), vars[:])
    }
  }
  if why, compiled := mech.rig_compile(&m.rig); !compiled do log.warnf("mech: %s", why)
}

// words_replace is `text` with every whole word `words[k]` put as `by[k]`, each word once over the text as it was.
@(private)
words_replace :: proc(text: string, words, by: []string) -> string {
  out := strings.builder_make(context.temp_allocator)
  is_word :: proc(c: u8) -> bool {return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9'}
  for i := 0; i < len(text); {
    if !is_word(text[i]) {
      strings.write_byte(&out, text[i])
      i += 1
      continue
    }
    j := i
    for j < len(text) && is_word(text[j]) do j += 1
    word := text[i:j]
    put := word
    for w, k in words do if w == word do put = by[k]
    strings.write_string(&out, put)
    i = j
  }
  return strings.to_string(out)
}
