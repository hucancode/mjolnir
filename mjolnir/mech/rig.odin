package mech

import "core:fmt"
import "core:slice"

// Axis is what a channel moves on its bone: a turn about the bone's x, y or z, or a slide along it.
Axis :: enum u8 {
  ROTATE_X,
  ROTATE_Y,
  ROTATE_Z,
  MOVE_X,
  MOVE_Y,
  MOVE_Z,
}

// Bone is a frame of the tree, placed at `rest` in its parent (in the root's space for parent -1) and moved there by its
// channels. Parents come before their children. A rest has no scale.
Bone :: struct {
  name:   string,
  parent: i32,
  rest:   [16]f32,
}

// Node is a rigid primitive following bone `bone`: unit mesh `unit` shaped by `param`, placed (and sized) by `local` in
// the bone's frame, glowing `glow` (0 none, 1 its colour lit).
Node :: struct {
  bone:  i32,
  unit:  Unit,
  param: f32,
  glow:  f32,
  local: [16]f32,
}

// Channel is one number of a pose, the value at its index in a value vector: how far bone `bone` turns (radians) or
// slides on `axis`, held in its stops lo..hi (free where lo >= hi), `base` when nothing sets it. A bone with no node is a
// control: its channels are numbers that drivers read.
Channel :: struct {
  bone:   i32,
  axis:   Axis,
  lo, hi: f32,
  base:   f32,
}

// Var is a driver's variable `name`, reading channel `channel`.
Var :: struct {
  name:    string,
  channel: i32,
}

// Driver sets channel `channel` to `expression` of its variables (and of `frame`, the time in frames), compiled into
// ops first..first+count of its rig.
Driver :: struct {
  channel:      i32,
  expression:   string,
  vars:         []Var,
  first, count: i32 `json:"-"`,
}

// Rig is a mech as it is authored and played: bones, the nodes following them, the channels moving them, the drivers
// setting channels from others, and the clips keyed on them. rig_compile readies the drivers.
Rig :: struct {
  bones:    [dynamic]Bone,
  nodes:    [dynamic]Node,
  channels: [dynamic]Channel,
  drivers:  [dynamic]Driver,
  clips:    [dynamic]Clip,
  ops:      [dynamic]Op `json:"-"`,
}

// rig_bone adds a bone; its index.
rig_bone :: proc(rig: ^Rig, name: string, parent: int, rest := IDENTITY) -> int {
  append(&rig.bones, Bone{name, i32(parent), transmute([16]f32)rest})
  return len(rig.bones) - 1
}

// rig_node adds a node of unit `unit` placed by `local` on bone `bone`; its index.
rig_node :: proc(rig: ^Rig, bone: int, unit: Unit, local := IDENTITY, param: f32 = 0, glow: f32 = 0) -> int {
  append(&rig.nodes, Node{i32(bone), unit, param, glow, transmute([16]f32)local})
  return len(rig.nodes) - 1
}

// rig_channel adds a channel moving `bone` on `axis`; its index.
rig_channel :: proc(rig: ^Rig, bone: int, axis: Axis, lo: f32 = 0, hi: f32 = 0, base: f32 = 0) -> int {
  append(&rig.channels, Channel{i32(bone), axis, lo, hi, base})
  return len(rig.channels) - 1
}

// rig_driver adds a driver setting `channel` to `expression` of `vars` (cloned). rig_compile readies it.
rig_driver :: proc(rig: ^Rig, channel: int, expression: string, vars: []Var) {
  append(&rig.drivers, Driver{channel = i32(channel), expression = expression, vars = slice.clone(vars)})
}

// rig_compile compiles every driver and orders them so each runs once the channels it reads are set. It fails on an
// expression that does not compile, a variable of no channel, or drivers that read each other round.
rig_compile :: proc(rig: ^Rig) -> (error: string, ok: bool) {
  clear(&rig.ops)
  names := make([dynamic]string, context.temp_allocator)
  slots := make([dynamic]i32, context.temp_allocator)
  for &d in rig.drivers {
    clear(&names)
    clear(&slots)
    for v in d.vars {
      if v.channel < 0 || int(v.channel) >= len(rig.channels) do return fmt.tprintf("driver of %s reads %q, which is no channel", channel_name(rig^, int(d.channel)), v.name), false
      append(&names, v.name)
      append(&slots, v.channel)
    }
    first := len(rig.ops)
    if why, compiled := expr_compile(d.expression, names[:], slots[:], &rig.ops); !compiled {
      return fmt.tprintf("driver of %s: %s", channel_name(rig^, int(d.channel)), why), false
    }
    d.first, d.count = i32(first), i32(len(rig.ops) - first)
  }
  writer := make([]int, len(rig.channels), context.temp_allocator)
  slice.fill(writer, -1)
  for d, i in rig.drivers do writer[d.channel] = i
  order := make([dynamic]int, context.temp_allocator)
  state := make([]u8, len(rig.drivers), context.temp_allocator)
  visit :: proc(rig: ^Rig, i: int, writer: []int, state: []u8, order: ^[dynamic]int) -> bool {
    if state[i] == 2 do return true
    if state[i] == 1 do return false
    state[i] = 1
    d := rig.drivers[i]
    for op in rig.ops[d.first:d.first + d.count] do if op.code == .LOAD && writer[op.index] >= 0 {
      visit(rig, writer[op.index], writer, state, order) or_return
    }
    state[i] = 2
    append(order, i)
    return true
  }
  for i in 0 ..< len(rig.drivers) {
    if !visit(rig, i, writer, state, &order) do return fmt.tprintf("drivers read each other round (%s)", channel_name(rig^, int(rig.drivers[i].channel))), false
  }
  sorted := make([]Driver, len(order), context.temp_allocator)
  for i, k in order do sorted[k] = rig.drivers[i]
  copy(rig.drivers[:], sorted)
  return "", true
}

// rig_destroy frees what the rig_* procs made. A rig from rig_load is freed with the allocator it was loaded into.
rig_destroy :: proc(rig: ^Rig) {
  for d in rig.drivers do delete(d.vars)
  delete(rig.bones)
  delete(rig.nodes)
  delete(rig.channels)
  delete(rig.drivers)
  delete(rig.clips)
  delete(rig.ops)
  rig^ = {}
}

// bone_find is the index of the bone named `name`.
bone_find :: proc(rig: Rig, name: string) -> (int, bool) {
  for b, i in rig.bones do if b.name == name do return i, true
  return -1, false
}

// channel_find is the index of the channel moving bone `bone` on `axis`.
channel_find :: proc(rig: Rig, bone: int, axis: Axis) -> (int, bool) {
  for c, i in rig.channels do if int(c.bone) == bone && c.axis == axis do return i, true
  return -1, false
}

// channel_name is how a channel is named to a person: its bone's name and its axis.
channel_name :: proc(rig: Rig, channel: int) -> string {
  c := rig.channels[channel]
  return fmt.tprintf("%s %v", rig.bones[c.bone].name, c.axis)
}

// bone_depth is how many bones hang above bone i.
bone_depth :: proc(rig: Rig, i: int) -> (depth: int) {
  for p := rig.bones[i].parent; p >= 0; p = rig.bones[p].parent do depth += 1
  return
}
