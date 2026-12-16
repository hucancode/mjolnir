package main

import rig "mjolnir/mech"

Model :: struct {
  parts:    []Part,
  assembly: []Instance,
  pose:     []Move,
  gait:     Gait,
}

Gait :: struct {
  pattern:                           rig.Pattern,
  stride, swing, height, shrug, lean, foot, toe: f32,
  period:                            [2]f32,
}

Unit :: enum u8 {
  BOX,
  WEDGE,
  CYLINDER,
  HALF_CYLINDER,
  QUARTER_CYLINDER,
  CONE,
  SPHERE,
  PILL_RING,
}

Plane :: enum u8 {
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
  mirror:   Plane,
}

JointKind :: rig.JointKind

Joint :: struct {
  name:     string,
  kind:     JointKind,
  bare:     bool,
  twist:    f32,
  extend:   f32,
  min, max: [3]f32,
}

Slot :: struct {
  name:                      string,
  position, normal, forward: [3]f32,
  mirror:                    Plane,
  count:                     int,
  step:                      [3]f32,
}

Part :: struct {
  name:   string,
  length: f32,
  joints: []Joint,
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

Twin :: enum u8 {
  NONE,
  WITH,
  OPPOSITE,
}

Amount :: struct {
  name:  string,
  value: [3]f32,
}

Move :: struct {
  delay:  f32,
  spread: f32,
  ramp:   [2]f32,
  twin:   Twin,
  by:     []Amount,
}
