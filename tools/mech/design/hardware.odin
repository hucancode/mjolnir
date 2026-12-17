package design

import "../../../mjolnir/geometry"
import "../../../mjolnir/mech"
import "../../../mjolnir/animation"
import "core:math"
import "core:math/linalg"

// Hardware is how the shapes of a joint are made, a rule that gives a joint's mechanism as primitive shapes. A joint
// is logic (joint_add); what it looks like is data in its part, and hardware_shapes writes that data.
//
//   HINGE   a clevis: two lugs closed by a base flange, a pin through their knuckles, a tang in the jaw.
//   PIN     a bare knuckle pin.
//   CARDAN  the parent's yoke and the child's, a quarter turn apart, pinned through one spider.
//   BALL    a ball in a socket, on a stud.
//   PIVOT   a turntable.
//   DISC    a hinge with a disc on each base: a shoulder's or a hip's, the part leaving the socket sideways.
//   SLIDE   nothing.
//
// `size` scales everything (1 is a hinge 1.6 wide); `min` and `max` are the joint's stops by frame axis, which size a
// ball's stud so its flange clears the socket over the range; `round` makes the top and bottom plates discs, of radius
// `plate` (0: as they fit the fork); a disc's female lugs are `extend` tang lengths longer than its male tang.
// `holder` is the ride (Shape.ride) of what the joint bolts onto, at the joint's pivot, and `first` the ride of the
// joint's first frame, 1 + its number among the frames of its part.
Hardware :: struct {
  kind:     JointKind,
  size:     f32,
  min, max: [3]f32,
  round:    [2]bool,
  plate:    [2]f32,
  extend:   f32,
  holder:   i32,
  first:    i32,
}

@(private = "file")
Dims :: struct {
  reach:                              f32,
  jaw, lug_t, lug_d, shank:           f32,
  pin_r, clr, pin_out:                f32,
  flange_t, flange_w:                 f32,
  ball_r, socket_r, stud_r, stud_len: f32,
  extend:                             f32,
  round:                              [2]bool,
  plate:                              [2]f32,
}

@(private = "file")
HINGE_REACH :: f32(0.5)
// A disc hinge's plates are thicker and its lugs and tang longer than a hinge's, long enough that the part, which
// starts where the male plate ends, clears the female plate's rim (their radius is hypot(1.6, LUG_D) / 2).
@(private = "file")
DISC_REACH :: f32(0.95)
@(private = "file")
DISC_PLATE :: f32(0.3)
@(private = "file")
LUG_D :: f32(1)
@(private = "file")
GAP :: 0.05
@(private = "file")
BALL_R :: 0.5
@(private = "file")
BALL_TILT :: 70 * math.RAD_PER_DEG

// hardware_dims measures every piece of a joint's hardware from its few values, so the pieces always fit: a lug clears
// the plate it rises from, a pin sits inside its lug, a ball's flange clears the socket over the joint's range.
@(private = "file")
hardware_dims :: proc(h: Hardware) -> (d: Dims) {
  switch h.kind {
  case .PIVOT:
    d.flange_w, d.flange_t = 1, 0.25
  case .HINGE, .CARDAN, .DISC:
    reach: f32 = HINGE_REACH if h.kind != .DISC else DISC_REACH
    plate: f32 = math.min(0.55, 0.4 * HINGE_REACH) if h.kind != .DISC else DISC_PLATE
    lug := math.min(LUG_D, 2 * (reach - plate - GAP))
    d.reach, d.flange_t, d.shank, d.lug_d = reach, plate, reach - plate, lug
    d.jaw, d.lug_t, d.clr = 0.5, 0.25, 0.05
    d.pin_r, d.pin_out = 0.4 * lug / 2, 0.075
    d.extend = h.extend * d.shank
  case .PIN:
    d.jaw, d.clr, d.pin_r, d.pin_out = 1, 0.05, 0.35, 0.1
  case .BALL:
    d.ball_r, d.flange_w, d.flange_t = BALL_R, 1.35, 0.2
    d.socket_r = BALL_R + 0.24
    d.stud_r = 0.3 * BALL_R
    t := ball_tilt(h.min, h.max)
    f := 0.375 * d.flange_w
    top := math.max(BALL_R + 0.1, math.min(f * math.tan(t), d.socket_r * math.sin(t)) + 0.02)
    d.stud_len = top - BALL_R
  case .SLIDE:
  }
  for p in ([]^f32{&d.reach, &d.jaw, &d.lug_t, &d.lug_d, &d.shank, &d.pin_r, &d.clr, &d.pin_out, &d.flange_t, &d.flange_w, &d.ball_r, &d.socket_r, &d.stud_r, &d.stud_len, &d.extend}) do p^ *= h.size
  d.round, d.plate = h.round, h.plate
  return
}

// ball_tilt is how far a ball's range tilts its stud from upright (x and z together), at most BALL_TILT.
@(private = "file")
ball_tilt :: proc(min, max: [3]f32) -> f32 {
  c: f32 = 1
  for k in ([]int{0, 2}) {
    if min[k] == max[k] do return BALL_TILT
    c *= math.cos(math.min(math.max(abs(min[k]), abs(max[k])), BALL_TILT))
  }
  return math.min(math.acos(c), BALL_TILT)
}

// hardware_gap is the joint's `gap` that its hardware fits: how far its pivot sits from what holds it and from its part.
hardware_gap :: proc(h: Hardware) -> [2]f32 {
  d := hardware_dims(h)
  switch h.kind {
  case .HINGE, .CARDAN:
    return {d.reach, d.reach}
  case .DISC:
    return {d.reach + d.extend, d.reach}
  case .BALL:
    return {d.ball_r * 0.55 + d.flange_t, d.ball_r + d.stud_len + d.flange_t}
  case .PIVOT:
    return {d.flange_t / 2, d.flange_t / 2}
  case .PIN, .SLIDE:
  }
  return {}
}

// hardware_width is how wide a kind's hardware is at size 1: what its size is fitted against.
hardware_width :: proc(kind: JointKind) -> f32 {
  switch kind {
  case .HINGE, .CARDAN, .DISC:
    return 1.6
  case .BALL:
    return 1.35
  case .PIN, .PIVOT, .SLIDE:
  }
  return 1
}

// hardware_plate is the radius of the plate on the top (the female side) or bottom of a hinge-like joint, or of a
// pivot's or ball's flange: what the plates a stack of joints meets at have to match.
hardware_plate :: proc(h: Hardware, top: bool) -> f32 {
  d := hardware_dims(h)
  switch h.kind {
  case .PIVOT, .BALL:
    return d.flange_w / 2
  case .HINGE, .PIN, .CARDAN, .DISC:
    return math.hypot((jaw_width(d) if top else d.jaw) + 2 * d.lug_t, d.lug_d) / 2
  case .SLIDE:
  }
  return 0
}

// hardware_shapes are the shapes of joint hardware `h`, each riding the frame it belongs to, the joint's own frame
// axes at its pivot.
hardware_shapes :: proc(h: Hardware, allocator := context.allocator) -> []Shape {
  d := hardware_dims(h)
  out := make([dynamic]Shape, allocator)
  female, f0 := h.holder, h.first
  switch h.kind {
  case .HINGE:
    hinge_female(&out, female, d)
    hinge_male(&out, f0, d)
  case .PIN:
    bare_pin(&out, female, d)
  case .CARDAN:
    hinge_female(&out, female, d)
    cardan_spider(&out, f0, d)
    cardan_yoke(&out, f0 + 1, d)
  case .PIVOT:
    cylinder(&out, female, d.flange_w / 2, d.flange_t / 2)
    cylinder(&out, f0, d.flange_w / 2, d.flange_t / 2, {0, -d.flange_t / 2, 0})
  case .DISC:
    d.round = {true, true}
    long := d
    long.shank += d.extend
    hinge_female(&out, f0, long)
    hinge_male(&out, f0 + 1, d)
  case .BALL:
    ball_female(&out, female, d)
    ball_male(&out, f0, d)
  case .SLIDE:
  }
  return out[:]
}

@(private = "file")
add :: proc(out: ^[dynamic]Shape, ride: i32, unit: mech.Unit, size, position: [3]f32, rotation: [3]f32 = {}) {
  if size.x <= 0 || size.y <= 0 || size.z <= 0 do return
  append(out, Shape{unit = unit, size = size, position = position, rotation = rotation, ride = ride})
}

@(private = "file")
box :: proc(out: ^[dynamic]Shape, ride: i32, size, position: [3]f32) {
  add(out, ride, .BOX, size, position)
}

// cylinder stands from `position` along its y, turned by Euler `rotation`.
@(private = "file")
cylinder :: proc(out: ^[dynamic]Shape, ride: i32, radius, height: f32, position: [3]f32 = {}, rotation: [3]f32 = {}) {
  along := linalg.mul(animation.joint_euler(rotation), [3]f32{0, height / 2, 0})
  add(out, ride, .CYLINDER, {2 * radius, height, 2 * radius}, position + along, rotation)
}

@(private = "file")
jaw_width :: proc(d: Dims) -> f32 {
  return d.jaw + 2 * d.lug_t + 2 * d.clr
}

@(private = "file")
SIDEWAYS :: [3]f32{0, 0, -math.PI / 2}
@(private = "file")
ACROSS :: [3]f32{math.PI / 2, 0, 0}

@(private = "file")
lug :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims, thickness, x, up: f32) {
  add(out, ride, .CYLINDER, {d.lug_d, thickness - 0.002, d.lug_d}, {x, 0, 0}, SIDEWAYS)
  box(out, ride, {thickness, d.shank, d.lug_d}, {x, up * d.shank / 2, 0})
}

@(private = "file")
hinge_base :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims, up: f32) {
  width := (jaw_width(d) if up > 0 else d.jaw) + 2 * d.lug_t
  y := up * (d.shank + d.flange_t / 2)
  plate := d.plate[0 if up > 0 else 1]
  if d.round[0 if up > 0 else 1] do cylinder(out, ride, plate if plate > 0 else math.hypot(width, d.lug_d) / 2, d.flange_t, {0, y - d.flange_t / 2, 0})
  else do box(out, ride, {width, d.flange_t, d.lug_d}, {0, y, 0})
}

@(private = "file")
hinge_female :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  x := jaw_width(d) / 2 + d.lug_t / 2
  lug(out, ride, d, d.lug_t, -x, 1)
  lug(out, ride, d, d.lug_t, x, 1)
  hinge_base(out, ride, d, 1)
  half := jaw_width(d) / 2 + d.lug_t + math.max(0.005, d.pin_out)
  add(out, ride, .CYLINDER, {2 * d.pin_r, 2 * half, 2 * d.pin_r}, {}, SIDEWAYS)
}

@(private = "file")
hinge_male :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  lug(out, ride, d, d.jaw + 2 * d.lug_t, 0, -1)
  hinge_base(out, ride, d, -1)
}

@(private = "file")
bare_pin :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  add(out, ride, .CYLINDER, {2 * d.pin_r, 2 * (d.jaw / 2 + d.pin_out), 2 * d.pin_r}, {}, SIDEWAYS)
}

// the cardan's spider: a block filling the parent yoke's jaw along x and the child's along z, with the child's pin
// through it
@(private = "file")
cardan_spider :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  box(out, ride, {d.jaw + 2 * d.lug_t, d.lug_d * 0.8, d.jaw}, {})
  half := d.jaw / 2 + d.lug_t + math.max(0.005, d.pin_out)
  add(out, ride, .CYLINDER, {2 * d.pin_r, 2 * half, 2 * d.pin_r}, {}, ACROSS)
}

// the cardan's child yoke: two lugs straddling the spider, closed by a base
@(private = "file")
cardan_yoke :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  x := d.jaw / 2 + d.lug_t / 2
  lug(out, ride, d, d.lug_t, -x, -1)
  lug(out, ride, d, d.lug_t, x, -1)
  hinge_base(out, ride, d, -1)
}

@(private = "file")
ball_female :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  drop := d.ball_r * 0.55
  cylinder(out, ride, d.flange_w / 2, d.flange_t, {0, -drop - d.flange_t, 0})
  cylinder(out, ride, d.socket_r, drop, {0, -drop, 0})
}

@(private = "file")
ball_male :: proc(out: ^[dynamic]Shape, ride: i32, d: Dims) {
  top := d.ball_r + d.stud_len
  add(out, ride, .SPHERE, {2 * d.ball_r, 2 * d.ball_r, 2 * d.ball_r}, {})
  cylinder(out, ride, d.stud_r, top)
  cylinder(out, ride, d.flange_w * 0.375, d.flange_t, {0, top, 0})
}

// joint_rig is joint `j` bolted onto `socket` of a holder bone, the rig's bone 0 at rest at the origin: the joint's
// bones and channels, and, when `j.size` is set, the hardware of `look` dressing them, its gaps the hardware's.
joint_rig :: proc(j: PartJoint, socket: geometry.Face, look: Hardware) -> Body {
  joint := j
  shapes: []Shape
  if j.size > 0 {
    spec := look
    spec.kind, spec.size, spec.min, spec.max, spec.extend, spec.holder, spec.first = j.kind, j.size, j.min, j.max, j.extend, 1, 2
    joint.gap = hardware_gap(spec)
    shapes = hardware_shapes(spec, context.temp_allocator)
  }
  joints := []PartJoint{joint}
  slots := []Slot{{name = "socket", position = socket.position, normal = socket.normal, forward = socket.forward}}
  parts := []Part{{name = "holder", slots = slots}, {name = "part", joints = joints, shapes = shapes}}
  assembly := []Instance{{name = "holder", part = "holder"}, {name = "part", part = "part", parent = "holder", slot = "socket"}}
  m := build({parts = parts, assembly = assembly})
  root := transmute(mech.Mat)m.rig.bones[0].rest
  m.rig.bones[0].rest = transmute([16]f32)mech.IDENTITY
  for &b in m.rig.bones[1:] do if b.parent == 0 do b.rest = transmute([16]f32)(root * transmute(mech.Mat)b.rest)
  for &n in m.rig.nodes do if n.bone == 0 do n.local = transmute([16]f32)(root * transmute(mech.Mat)n.local)
  return m
}

// JOINT_FRAMES is how many bones (frames) each kind of joint turns on.
@(rodata)
JOINT_FRAMES := [JointKind]i32 {
  .HINGE  = 1,
  .PIN    = 1,
  .CARDAN = 2,
  .BALL   = 1,
  .PIVOT  = 1,
  .SLIDE  = 1,
  .DISC   = 3,
}

// dress is `model`, in the temp allocator, with every joint that has a `size` given the gap and the hardware that size fits, on the part's
// shapes riding the joint's frames; each joint of a part bolts onto the one before it.
dress :: proc(model: Model) -> Model {
  out := model
  out.parts = make([]Part, len(model.parts), context.temp_allocator)
  for part, i in model.parts {
    dressed := part
    dressed.joints = make([]PartJoint, len(part.joints), context.temp_allocator)
    shapes := make([dynamic]Shape, context.temp_allocator)
    append(&shapes, ..part.shapes)
    frames: i32
    for j, k in part.joints {
      dressed.joints[k] = j
      if j.size > 0 {
        spec := Hardware{kind = j.kind, size = j.size, min = j.min, max = j.max, extend = j.extend, holder = 1 if frames == 0 else -(frames + 1), first = frames + 2}
        dressed.joints[k].gap = hardware_gap(spec)
        append(&shapes, ..hardware_shapes(spec, context.temp_allocator))
      }
      frames += JOINT_FRAMES[j.kind]
    }
    dressed.shapes = shapes[:]
    out.parts[i] = dressed
  }
  return out
}
