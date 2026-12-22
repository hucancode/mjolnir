package mech

import "../mechjoint"
import "core:fmt"
import "core:log"
import "core:slice"

// Axis is what a piece moves on: a turn about its x, y or z, or a slide along it.
Axis :: enum u8 {
  ROTATE_X,
  ROTATE_Y,
  ROTATE_Z,
  MOVE_X,
  MOVE_Y,
  MOVE_Z,
}

AXES :: len(Axis)

// Node is a rigid primitive following piece `piece`: unit mesh `unit` shaped by `param`, placed (and sized) by `local` in
// the piece's frame, of material `material` (its look is the drawer's business).
Node :: struct {
  piece:    i32,
  unit:     mechjoint.Unit,
  param:    f32,
  material: string,
  local:    Mat,
}

// Var is a driver's variable `name`, reading `axis` of piece `piece`.
Var :: struct {
  name:  string,
  piece: string,
  axis:  Axis,
}

// Driver sets `axis` of piece `piece` to `expression` of its variables (and of `frame`, the time in frames).
Driver :: struct {
  piece:      string,
  axis:       Axis,
  expression: string,
  vars:       []Var,
}

// Rig is a mech as it is authored and played: the pieces of an object tree, the drivers setting an axis from others, the
// controls that reach pieces for others, and the clips keyed on them; rig_build makes the nodes that draw them and rig_compile readies the drivers.
// A pose is one number per axis of every piece, at slot `piece * AXES + axis` (slot_of) of a []f32.
Rig :: struct {
  pieces:  [dynamic]Piece,
  drivers: [dynamic]Driver,
  clips:   [dynamic]Clip,
  controls: [dynamic]Control,
  nodes:   [dynamic]Node `json:"-"`,
  ops:     [dynamic]Op `json:"-"`,
}

// rig_make is the rig of `pieces` (parents first), `clips` and `drivers` (their variables copied), built and compiled; it fails as
// rig_compile does. Everything it makes is made with `allocator`.
rig_make :: proc(pieces: []Piece, clips: []Clip = nil, drivers: []Driver = nil, controls: []Control = nil, allocator := context.allocator) -> (rig: Rig, error: string, ok: bool) {
  context.allocator = allocator
  append(&rig.pieces, ..pieces)
  append(&rig.clips, ..clips)
  append(&rig.controls, ..controls)
  for d in drivers {
    owned := d
    owned.vars = slice.clone(d.vars)
    append(&rig.drivers, owned)
  }
  rig_build(&rig)
  error, ok = rig_compile(&rig)
  return
}

// piece_find is the index of the piece named `name`.
piece_find :: proc(rig: Rig, name: string) -> (int, bool) {
  for p, i in rig.pieces do if p.name == name do return i, true
  return -1, false
}

// slot_of is where axis `axis` of piece `piece` is in a pose.
slot_of :: #force_inline proc(piece: int, axis: Axis) -> int {
  return piece * AXES + int(axis)
}

// piece_slot is the slot of the axis `axis` of the piece named `name`.
piece_slot :: proc(rig: Rig, name: string, axis: Axis) -> (slot: int, ok: bool) {
  piece := piece_find(rig, name) or_return
  return slot_of(piece, axis), true
}

// slot_name is how a slot is named to a person: its piece's name and its axis.
slot_name :: proc(rig: Rig, slot: int) -> string {
  return fmt.tprintf("%s %v", rig.pieces[slot / AXES].name, Axis(slot % AXES))
}

// rig_compile binds each curve of the clips to the slot it moves (a curve of no piece is bound to -1 and warned of), and
// binds the controls to their pieces, and compiles the drivers into one program of the rig's `ops`, each driver's expression ending in a store to the slot it
// sets, in an order where each runs once the values it reads are set. It fails on an expression that does not compile, a piece
// that is none, or drivers that read each other round.
rig_compile :: proc(rig: ^Rig) -> (error: string, ok: bool) {
  clear(&rig.ops)
  for clip in rig.clips do for &c in clip.curves {
    slot, found := piece_slot(rig^, c.piece, c.axis)
    c.slot = i32(slot) if found else -1
    if !found do log.warnf("mech: clip %q moves %q, which the rig has no piece of", clip.name, c.piece)
  }
  names := make([dynamic]string, context.temp_allocator)
  slots := make([dynamic]i32, context.temp_allocator)
  programs := make([dynamic]Op, context.temp_allocator)
  span := make([][2]int, len(rig.drivers), context.temp_allocator)
  sets := make([]int, len(rig.drivers), context.temp_allocator)
  for d, i in rig.drivers {
    set, found := piece_slot(rig^, d.piece, d.axis)
    if !found do return fmt.tprintf("a driver sets %q, which is no piece", d.piece), false
    sets[i] = set
    clear(&names)
    clear(&slots)
    for v in d.vars {
      read, found := piece_slot(rig^, v.piece, v.axis)
      if !found do return fmt.tprintf("driver of %s reads %q of %q, which is no piece", slot_name(rig^, set), v.name, v.piece), false
      append(&names, v.name)
      append(&slots, i32(read))
    }
    first := len(programs)
    if why, compiled := expr_compile(d.expression, names[:], slots[:], &programs); !compiled {
      return fmt.tprintf("driver of %s: %s", slot_name(rig^, set), why), false
    }
    span[i] = {first, len(programs)}
  }
  writer := make([]int, len(rig.pieces) * AXES, context.temp_allocator)
  slice.fill(writer, -1)
  for set, i in sets do writer[set] = i
  state := make([]u8, len(rig.drivers), context.temp_allocator)
  visit :: proc(rig: ^Rig, i: int, programs: []Op, span: [][2]int, sets, writer: []int, state: []u8) -> bool {
    if state[i] == 2 do return true
    if state[i] == 1 do return false
    state[i] = 1
    for op in programs[span[i].x:span[i].y] do if op.code == .LOAD && writer[op.index] >= 0 {
      visit(rig, writer[op.index], programs, span, sets, writer, state) or_return
    }
    state[i] = 2
    append(&rig.ops, ..programs[span[i].x:span[i].y])
    append(&rig.ops, Op{code = .STORE, index = i32(sets[i])})
    return true
  }
  for i in 0 ..< len(rig.drivers) {
    if !visit(rig, i, programs[:], span, sets, writer, state) do return fmt.tprintf("drivers read each other round (%s)", slot_name(rig^, sets[i])), false
  }
  return controls_bind(rig)
}

// rig_destroy frees what rig_make made. A rig from rig_load is freed with the allocator it was loaded into.
rig_destroy :: proc(rig: ^Rig) {
  for d in rig.drivers do delete(d.vars)
  delete(rig.pieces)
  delete(rig.drivers)
  delete(rig.clips)
  for c in rig.controls {
    delete(c.bound.chain)
    delete(c.bound.handles)
  }
  delete(rig.controls)
  delete(rig.nodes)
  delete(rig.ops)
  rig^ = {}
}

// piece_depth is how many pieces hang above piece i.
@(private)
piece_depth :: proc(rig: Rig, i: int) -> (depth: int) {
  for p := rig.pieces[i].parent; p >= 0; p = rig.pieces[p].parent do depth += 1
  return
}
