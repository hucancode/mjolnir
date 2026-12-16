package mech


Model :: struct {
  parts:    []Part,
  assembly: []Instance,
  pose:     []Amount,
  pattern:  Pattern,
  gait:     Gait,
  clips:    []Clip,
}

Symmetry :: enum u8 {
  NONE,
  X,
  Y,
  Z,
}

Shape :: struct {
  unit:     Unit,
  param:    f32,
  stretch:  bool,
  glow:     bool,
  position: [3]f32,
  rotation: [3]f32,
  size:     [3]f32,
  mirror:   Symmetry,
}

PartJoint :: struct {
  name:     string,
  kind:     JointKind,
  bare:     bool,
  twist:    f32,
  extend:   f32,
  size:     f32,
  min, max: [3]f32,
  flip:     [3]bool,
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
  leg:    bool,
}

// Amount is `values` added to the channel `name` (a joint's `part.joint`, joint_part names), one value per axis the joint turns or slides on.
Amount :: struct {
  name:   string,
  values: []f32,
}
