package design

import "../../../mjolnir/mech"

// A design is a mech made of parts declared once and placed many times: an instance of a part held by a slot of another,
// mirrored to both sides, repeated in rows and copies, its joints dressed in hardware. build turns it into the flat
// mech.Rig a .mech file holds; the rig is what the engine plays and Blender edits.

Model :: struct {
  parts:    []Part,
  assembly: []Instance,
  pose:     []Amount,
  clips:    []Clip,
}

Symmetry :: enum u8 {
  NONE,
  X,
  Y,
  Z,
}

Shape :: struct {
  unit:     mech.Unit,
  param:    f32,
  stretch:  bool,
  glow:     bool,
  position: [3]f32,
  rotation: [3]f32,
  size:     [3]f32,
  mirror:   Symmetry,
  ride:     i32,
}

PartJoint :: struct {
  name:     string,
  kind:     JointKind,
  twist:    f32,
  min, max: [3]f32,
  flip:     [3]bool,
  gap:      [2]f32,
  size:     f32,
  extend:   f32,
}

Slot :: struct {
  name:                      string,
  position, normal, forward: [3]f32,
  mirror:                    Symmetry,
  count:                     int,
  step:                      [3]f32,
}

Part :: struct {
  name:   string,
  length: f32,
  joints: []PartJoint,
  slots:  []Slot,
  shapes: []Shape,
}

Instance :: struct {
  name:   string,
  part:   string,
  parent: string,
  slot:   string,
  twist:  f32,
  repeat: int,
  taper:  f32,
  rig:    Rigging,
}

// Rigging is what an instance adds to the rig, expanded with the instance onto every place it makes (a mirrored side, a
// row of a slot, a copy of a repeat), each naming its own: `place.name`. Names in it are relative to the place.
Rigging :: struct {
  props:  []Prop,
  drives: []Drive,
}

// Prop is a number named `name`, at `value`: the x turn of a control bone `place.name` under the place's part.
Prop :: struct {
  name:  string,
  value: f32,
}

// Drive sets number `index` of value `target` to `expression`. Its variables are `vars`, and `copy` and `copies` (which copy of a repeat this
// place is, from 0, and how many there are).
Drive :: struct {
  target:     string,
  index:      int,
  expression: string,
  vars:       []Var,
}

// Var names a value for an expression: `value` is `instance.channel` (`channel` a joint's or a prop's), the place of `instance` the one on this place's side, row and copy, `component` its k-th number.
Var :: struct {
  name:      string,
  value:     string,
  component: int,
}

// Amount is `values` added to the channel `name` (a joint's `part.joint`, joint_part names), one value per axis the joint turns or slides on.
Amount :: struct {
  name:   string,
  values: []f32,
}

// Component is what a curve of a design's clip moves: a turn or slide of the joint frame it names, or a prop (VALUE).
Component :: enum u8 {
  ROTATE_X,
  ROTATE_Y,
  ROTATE_Z,
  MOVE_X,
  MOVE_Y,
  MOVE_Z,
  VALUE,
}

// Curve is a mech.Curve keyed on the design's names: `joint` a bone (`place.joint`, `#k` for a joint's k-th bone) or a
// prop, its values the rig's (as Blender shows them, a mirrored side's turn included).
Curve :: struct {
  joint:                       string,
  component:                   Component,
  first, count:                i32,
  extrapolation:               mech.Extrapolation,
  smoothing:                   mech.Smoothing,
  before, after:               mech.Cycle,
  before_cycles, after_cycles: i32,
}

Clip :: struct {
  name:          string,
  fps, fps_base: f32,
  range:         [2]f32,
  curves:        []Curve,
  keys:          []mech.Key,
}
