package mech

import "../geometry"
import "core:math/linalg"

// Kind is how a frame moves on its values: PIN turns about its x by one value, SPIN about its y by
// one, BALL about x, y and z (in that order) by three, SLIDE along x, y and z by three; FIXED takes
// none.
Kind :: enum u8 {
  FIXED,
  PIN,
  SPIN,
  BALL,
  SLIDE,
}

// how many values each kind takes
@(rodata)
KIND_VALUES := [Kind]int {
  .FIXED = 0,
  .PIN   = 1,
  .SPIN  = 1,
  .BALL  = 3,
  .SLIDE = 3,
}

// Frame is one joint of the tree: placed at `rest` in its parent (the root's space for parent -1),
// then moved by values first..first+KIND_VALUES[kind], each held in its stops lo..hi (free where
// lo >= hi) and taken `turn` times (a mirrored side's -1). Parents come before their children.
Frame :: struct {
  parent: i32,
  kind:   Kind,
  first:  i32,
  rest:   geometry.Transform,
  turn:   [3]f32,
  lo, hi: [3]f32,
}

// Piece is one rigid primitive: unit mesh `unit` (an id of yours, a Drawer's unit) placed by `local`
// in its frame, coloured `color`, glowing `glow` (0 none, 1 its colour lit). It belongs to `group`,
// the part it gathers into while the body assembles.
Piece :: struct {
  frame, unit, group: i32,
  local:              matrix[4, 4]f32,
  color:              [4]f32,
  glow:               f32,
}

// Group is a part of the body as it assembles: its pieces gather in front of frame `frame`, along
// `normal` (frame space), then the part flies home onto the frame.
Group :: struct {
  frame:  i32,
  normal: [3]f32,
}

// Rig is a mech: its frames, pieces and groups, and how many values a pose of it takes.
Rig :: struct {
  frames: [dynamic]Frame,
  pieces: [dynamic]Piece,
  groups: [dynamic]Group,
  values: int,
}

// FREE are stops that hold nothing.
FREE :: [2][3]f32{}

// rig_frame adds a frame and the values it moves on; its index.
rig_frame :: proc(rig: ^Rig, parent: int, kind: Kind, rest := geometry.TRANSFORM_IDENTITY, turn := [3]f32{1, 1, 1}, stops := FREE) -> int {
  append(&rig.frames, Frame{parent = i32(parent), kind = kind, first = i32(rig.values), rest = rest, turn = turn, lo = stops[0], hi = stops[1]})
  rig.values += KIND_VALUES[kind]
  return len(rig.frames) - 1
}

// rig_group adds a group gathering in front of `frame` along `normal`; its index.
rig_group :: proc(rig: ^Rig, frame: int, normal := [3]f32{0, 1, 0}) -> int {
  append(&rig.groups, Group{i32(frame), linalg.normalize0(normal)})
  return len(rig.groups) - 1
}

// rig_piece adds a piece of unit `unit` seated at `seat` in `frame`, of group `group`.
rig_piece :: proc(rig: ^Rig, frame, unit, group: int, seat: geometry.Transform, color := [4]f32{1, 1, 1, 1}, glow: f32 = 0) {
  append(&rig.pieces, Piece{i32(frame), i32(unit), i32(group), linalg.matrix4_from_trs_f32(seat.position, seat.rotation, seat.scale), color, glow})
}

rig_destroy :: proc(rig: ^Rig) {
  delete(rig.frames)
  delete(rig.pieces)
  delete(rig.groups)
  rig^ = {}
}

// frame_depth is how many frames hang above frame i.
frame_depth :: proc(rig: Rig, i: int) -> (depth: int) {
  for p := rig.frames[i].parent; p >= 0; p = rig.frames[p].parent do depth += 1
  return
}

// frame_axis is the axis frame f turns about or slides along by its value k, in its parent's space.
frame_axis :: proc(f: Frame, k: int) -> [3]f32 {
  axis: [3]f32
  axis[k if f.kind != .SPIN else 1] = 1
  return linalg.mul(f.rest.rotation, axis)
}
