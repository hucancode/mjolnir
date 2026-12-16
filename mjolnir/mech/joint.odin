package mech

import "../geometry"
import "core:math"
import "core:math/linalg"

// Joint hardware: a catalogue of mechanisms, each with its own pieces, the frames it turns on and the two faces its
// neighbours bolt onto. A joint's female half rides the parent's frame, its male half its own; a part never works out
// how far a joint reaches, it bolts onto the faces.
//
//   HINGE   a clevis: two lugs closed by a base flange, a pin through their knuckles, a tang in the jaw. Turns about x.
//   PIN     a bare knuckle pin. Turns about x.
//   CARDAN  a universal joint: the parent's yoke and the child's, a quarter turn apart, pinned through one spider.
//           Turns about x, then about z.
//   BALL    a ball in a socket, on a stud. Turns about x, y, z.
//   PIVOT   a turntable. Turns about y.
//   DISC    a hinge with a disc on each base, three turntables and a pin in series: the female disc spins on the
//           socket (y), the pin swings (x) with its rest quarter-turned, the male disc turns the part (y). The part
//           leaves the socket sideways, along the female's -z: a shoulder's or a hip's.
//   SLIDE   a sleeve and ram: moves along x, y, z, with no hardware.
JointKind :: enum u8 {
  HINGE,
  PIN,
  CARDAN,
  BALL,
  PIVOT,
  SLIDE,
  DISC,
}

// Hardware is the unit meshes (ids of yours) the pieces of a joint are made of; they span -1..1 on a box, and a
// cylinder (radius 1, y -0.5..0.5) and sphere (radius 1) are scaled by the piece.
Hardware :: struct {
  box, cylinder, sphere: int,
}

// Mount is a place on a frame of the body (`bone`), where a part's shapes and slots sit.
Mount :: struct {
  bone:  int,
  place: geometry.Transform,
}

// JOINT_VALUES is how many values (axes) each kind turns or slides on.
@(rodata)
JOINT_VALUES := [JointKind]int {
  .HINGE  = 1,
  .PIN    = 1,
  .CARDAN = 2,
  .BALL   = 3,
  .PIVOT  = 1,
  .SLIDE  = 3,
  .DISC   = 3,
}

// joint_axes are the axes of a joint's frame its values turn about (slide along), in order. A disc's second turntable
// has no axis of its own to index its stops by: they sit at z.
joint_axes :: proc(kind: JointKind) -> [3]int {
  switch kind {
  case .HINGE, .PIN:
    return {0, 0, 0}
  case .CARDAN:
    return {0, 2, 0}
  case .PIVOT:
    return {1, 1, 1}
  case .BALL, .SLIDE:
    return {0, 1, 2}
  case .DISC:
    return {1, 0, 2}
  }
  return {}
}

// Dims measures every piece of a joint's hardware from its few values, so the pieces always fit: a lug clears the
// plate it rises from, a pin sits inside its lug, a ball's flange clears the socket over the joint's range.
@(private)
Dims :: struct {
  reach:                              f32,
  jaw, lug_t, lug_d, shank:           f32,
  pin_r, clr, pin_out:                f32,
  flange_t, flange_w:                 f32,
  round_top, round_bottom:            bool,
  plate:                              [2]f32,
  ball_r, socket_r, stud_r, stud_len: f32,
  extend:                             f32,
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

@(private)
joint_dims :: proc(kind: JointKind, size: f32, min, max: [3]f32, extend: f32 = 0) -> (d: Dims) {
  switch kind {
  case .PIVOT:
    d.flange_w, d.flange_t = 1, 0.25
  case .HINGE, .CARDAN, .DISC:
    reach: f32 = HINGE_REACH if kind != .DISC else DISC_REACH
    plate: f32 = math.min(0.55, 0.4 * HINGE_REACH) if kind != .DISC else DISC_PLATE
    lug := math.min(LUG_D, 2 * (reach - plate - GAP))
    d.reach, d.flange_t, d.shank, d.lug_d = reach, plate, reach - plate, lug
    d.jaw, d.lug_t, d.clr = 0.5, 0.25, 0.05
    d.pin_r, d.pin_out = 0.4 * lug / 2, 0.075
    d.extend = extend * d.shank
  case .PIN:
    d.jaw, d.clr, d.pin_r, d.pin_out = 1, 0.05, 0.35, 0.1
  case .BALL:
    d.ball_r, d.flange_w, d.flange_t = BALL_R, 1.35, 0.2
    d.socket_r = BALL_R + 0.24
    d.stud_r = 0.3 * BALL_R
    // the male flange's rim, radius f, `top` out on the stud and tilted by t, stays clear of the socket's rim
    t := ball_tilt(min, max)
    f := 0.375 * d.flange_w
    top := math.max(BALL_R + 0.1, math.min(f * math.tan(t), d.socket_r * math.sin(t)) + 0.02)
    d.stud_len = top - BALL_R
  case .SLIDE:
  }
  for p in ([]^f32{&d.reach, &d.jaw, &d.lug_t, &d.lug_d, &d.shank, &d.pin_r, &d.clr, &d.pin_out, &d.flange_t, &d.flange_w, &d.ball_r, &d.socket_r, &d.stud_r, &d.stud_len, &d.extend}) do p^ *= size
  return
}

// joint_width is how wide a kind's hardware is at size 1: what its size is fitted against.
joint_width :: proc(kind: JointKind) -> f32 {
  switch kind {
  case .HINGE, .CARDAN, .DISC:
    return 1.6
  case .PIN:
    return 1
  case .BALL:
    return 1.35
  case .PIVOT:
    return 1
  case .SLIDE:
  }
  return 1
}

// JOINT_FIT is how wide a joint's hardware is, in widths of the narrower of the two parts it joins.
JOINT_FIT :: 1.0

// joint_size is the size of a joint's hardware that fits between two parts `girth` wide.
joint_size :: proc(kind: JointKind, girth: f32) -> f32 {
  return JOINT_FIT * girth / joint_width(kind)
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

// joint_mounts are the face a joint bolts onto its socket with and the face its part bolts onto, in the joint's
// frames: the parent's and the last bone's. The hardware takes room, so the pivot sits between them.
joint_mounts :: proc(kind: JointKind, size: f32, min, max: [3]f32, extend: f32 = 0) -> (a, b: geometry.Face) {
  d := joint_dims(kind, size, min, max, extend)
  switch kind {
  case .BALL:
    return {{0, -(d.ball_r * 0.55 + d.flange_t), 0}, {0, -1, 0}, {0, 0, 1}}, {{0, d.ball_r + d.stud_len + d.flange_t, 0}, {0, 1, 0}, {0, 0, 1}}
  case .PIVOT:
    return {{0, d.flange_t / 2, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -d.flange_t / 2, 0}, {0, -1, 0}, {1, 0, 0}}
  case .HINGE, .PIN:
    return {{0, d.reach, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -d.reach, 0}, {0, -1, 0}, {1, 0, 0}}
  case .DISC:
    return {{0, d.reach + d.extend, 0}, {0, 1, 0}, {1, 0, 0}}, {{}, {0, -1, 0}, {1, 0, 0}}
  case .CARDAN:
    // the child's yoke is a quarter turn about y from the parent's, so its x runs along the parent's z
    return {{0, d.reach, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -d.reach, 0}, {0, -1, 0}, {0, 0, 1}}
  case .SLIDE:
  }
  return {{}, {0, 1, 0}, {1, 0, 0}}, {{}, {0, -1, 0}, {1, 0, 0}}
}

// Joint is what the engine builds a joint from: its mechanism and size, its stops per value axis, and which of its
// plates turn round (a hinge's top and bottom, next to a turntable in a stack) and how wide, top and bottom (0: as they
// fit the fork). A disc's female lugs are `extend` tang lengths longer than its male tang. joint_stack sizes the plates
// so the ones a stack meets at match.
Joint :: struct {
  kind:     JointKind,
  size:     f32,
  min, max: [3]f32,
  round:    [2]bool,
  plate:    [2]f32,
  flip:     [3]bool,
  extend:   f32,
}

// Builder is where a joint's pieces go: the rig, the group they belong to and the units they are made of.
Builder :: struct {
  rig:   ^Rig,
  group: int,
  units: Hardware,
}

// joint_add bolts joint `j` onto `socket` of `parent`: its frames at its pivot and its hardware. `turn` is each
// value's sign (a mirrored side turns the other way). It returns the mount the next joint or the part bolts onto (with
// the part's own face) and the first of the joint's frames.
joint_add :: proc(b: Builder, parent: Mount, socket: geometry.Face, j: Joint, turn: [3]f32) -> (out: Mount, first: int) {
  a, c := joint_mounts(j.kind, j.size, j.min, j.max, j.extend)
  female := Mount{parent.bone, geometry.transform_mul(parent.place, geometry.seat(socket, a))}
  axes := joint_axes(j.kind)
  d := joint_dims(j.kind, j.size, j.min, j.max, j.extend)
  d.round_top, d.round_bottom = j.round[0], j.round[1]
  d.plate = j.plate
  frame :: proc(b: Builder, parent: int, kind: Kind, rest: geometry.Transform, turn: [3]f32, lo, hi: [3]f32) -> int {
    return rig_frame(b.rig, parent, kind, rest, turn, {lo, hi})
  }
  place := geometry.Transform{female.place.position, female.place.rotation, 1}
  bone := female.bone
  male: Mount
  switch j.kind {
  case .HINGE, .PIN:
    first = frame(b, bone, .PIN, place, turn, {j.min[0], 0, 0}, {j.max[0], 0, 0})
    male = {first, geometry.TRANSFORM_IDENTITY}
    if j.kind == .PIN {
      bare_pin(b, female, d)
    } else {
      hinge_female(b, female, d)
      hinge_male(b, male, d)
    }
  case .CARDAN:
    first = frame(b, bone, .PIN, place, turn, {j.min[0], 0, 0}, {j.max[0], 0, 0})
    spider := Mount{first, geometry.TRANSFORM_IDENTITY}
    quarter := geometry.Transform{{}, linalg.quaternion_angle_axis_f32(math.PI / 2, {0, 1, 0}), 1}
    next := frame(b, first, .PIN, quarter, {turn[1], 1, 1}, {j.min[2], 0, 0}, {j.max[2], 0, 0})
    male = {next, geometry.TRANSFORM_IDENTITY}
    hinge_female(b, female, d)
    cardan_spider(b, spider, d)
    cardan_yoke(b, male, d)
  case .PIVOT:
    first = frame(b, bone, .SPIN, place, turn, {j.min[1], 0, 0}, {j.max[1], 0, 0})
    male = {first, geometry.TRANSFORM_IDENTITY}
    cylinder(b, female, d.flange_w / 2, d.flange_t / 2)
    cylinder(b, male, d.flange_w / 2, d.flange_t / 2, {0, -d.flange_t / 2, 0})
  case .DISC:
    d.round_top, d.round_bottom = true, true
    first = frame(b, bone, .SPIN, place, turn, {j.min[1], 0, 0}, {j.max[1], 0, 0})
    quarter := geometry.Transform{{}, linalg.quaternion_angle_axis_f32(math.PI / 2, {1, 0, 0}), 1}
    pin := frame(b, first, .PIN, quarter, {turn[1], 1, 1}, {j.min[0], 0, 0}, {j.max[0], 0, 0})
    next := frame(b, pin, .SPIN, {{0, -d.reach, 0}, linalg.QUATERNIONF32_IDENTITY, 1}, {turn[2], 1, 1}, {j.min[2], 0, 0}, {j.max[2], 0, 0})
    male = {next, geometry.TRANSFORM_IDENTITY}
    long := d
    long.shank += d.extend
    hinge_female(b, Mount{first, geometry.TRANSFORM_IDENTITY}, long)
    hinge_male(b, Mount{pin, geometry.TRANSFORM_IDENTITY}, d)
  case .BALL:
    first = frame(b, bone, .BALL, place, turn, j.min, j.max)
    male = {first, geometry.TRANSFORM_IDENTITY}
    ball_female(b, female, d)
    ball_male(b, male, d)
  case .SLIDE:
    first = frame(b, bone, .SLIDE, place, turn, j.min, j.max)
  }
  last := len(b.rig.frames) - 1
  return {last, geometry.seat(c, PART_FACE)}, first
}

// joint_stack bolts `joints` one onto the next from `socket` of `parent` (joint_add each, `turns` its own): the
// plates between a pivot and its neighbours turn round. It returns the mount the part bolts onto and the first frame.
joint_stack :: proc(b: Builder, parent: Mount, socket: geometry.Face, joints: []Joint, turns: [][3]f32) -> (out: Mount, first: int) {
  first = len(b.rig.frames)
  out = parent
  face := socket
  stacked := make([]Joint, len(joints), context.temp_allocator)
  copy(stacked, joints)
  stack_plates(stacked)
  for j, i in stacked {
    out, _ = joint_add(b, out, face, j, turns[i])
    face = STRAIGHT
  }
  return
}

// stack_plates fits `joints` stacked one onto the next: the plates between a pivot and its neighbours turn round and meet in one width.
stack_plates :: proc(stacked: []Joint) {
  for &j, i in stacked {
    j.round = {i > 0 && stacked[i - 1].kind == .PIVOT, i + 1 < len(stacked) && stacked[i + 1].kind == .PIVOT}
    j.plate = {plate_width(j, true), plate_width(j, false)}
    if j.kind == .DISC do j.plate = math.max(j.plate[0], j.plate[1])
  }
  for i in 1 ..< len(stacked) {
    meet := math.max(stacked[i - 1].plate[1], stacked[i].plate[0])
    stacked[i - 1].plate[1], stacked[i].plate[0] = meet, meet
  }
}

// plate_width is the radius of the plate on the top (the female side) or bottom of joint `j` as it fits its hardware.
@(private = "file")
plate_width :: proc(j: Joint, top: bool) -> f32 {
  d := joint_dims(j.kind, j.size, j.min, j.max)
  switch j.kind {
  case .PIVOT, .BALL:
    return d.flange_w / 2
  case .HINGE, .PIN, .CARDAN, .DISC:
    return math.hypot((jaw_width(d) if top else d.jaw) + 2 * d.lug_t, d.lug_d) / 2
  case .SLIDE:
  }
  return 0
}

// STRAIGHT is where a joint bolts onto the one before it: its mount's origin, facing -y.
@(private = "file")
STRAIGHT :: geometry.Face{{}, {0, -1, 0}, {1, 0, 0}}

// mount_facing turns what bolts on at `m` (a part's mount, joint_add) to stand as `facing` in the rig's rest pose
// (every value 0), in world axes: the part is built as it stands, however the joints under it are turned.
mount_facing :: proc(rig: Rig, m: Mount, facing: quaternion128) -> Mount {
  world := make([]Mat, len(rig.frames), context.temp_allocator)
  frames_world(rig, make([]f32, rig.values, context.temp_allocator), 1, world)
  held := linalg.quaternion_from_matrix4_f32(world[m.bone])
  return {m.bone, {m.place.position, linalg.normalize(linalg.quaternion_inverse(held) * facing), 1}}
}

// joint_part hangs a part on `joints` stacked from `socket` of `parent`: the part is built from the returned builder
// and mount, seated by its own `face` and standing as `facing`. Its group gathers in front of the last joint, so the
// part and its joints assemble as one. `first` is the stack's first frame.
// Here a joint's size is the girth of the parts it joins, its stops (min, max) and `flip` (a mirrored side turns the
// other way) are by value, in the order the joint turns.
joint_part :: proc(rig: ^Rig, parent: Mount, socket: geometry.Face, joints: []Joint, facing := linalg.QUATERNIONF32_IDENTITY, face := PART_FACE) -> (b: Builder, m: Mount, first: int) {
  stack := make([]Joint, len(joints), context.temp_allocator)
  turns := make([][3]f32, len(joints), context.temp_allocator)
  for j, i in joints {
    stack[i] = j
    stack[i].size = joint_size(j.kind, j.size)
    stack[i].min, stack[i].max = {}, {}
    axes := joint_axes(j.kind)
    for v in 0 ..< JOINT_VALUES[j.kind] do stack[i].min[axes[v]], stack[i].max[axes[v]] = j.min[v], j.max[v]
    for v in 0 ..< 3 do turns[i][v] = 1 - 2 * f32(int(j.flip[v]))
  }
  b = {rig, rig_group(rig, parent.bone), rig.units}
  m, first = joint_stack(b, parent, socket, stack, turns)
  last := stack[len(stack) - 1]
  _, c := joint_mounts(last.kind, last.size, last.min, last.max)
  m.place = geometry.seat(c, face)
  rig.groups[b.group] = {i32(m.bone), -linalg.mul(m.place.rotation, face.normal)}
  m = mount_facing(rig^, m, facing)
  return
}

// PART_FACE is where a part sits on what holds it: its origin, +y toward the joint, +x forward.
PART_FACE :: geometry.Face{{}, {0, 1, 0}, {1, 0, 0}}

@(private = "file")
piece :: proc(b: Builder, f: Mount, unit: int, scale: [3]f32, position: [3]f32 = {}, rotation := linalg.QUATERNIONF32_IDENTITY) {
  if scale.x <= 0 || scale.y <= 0 || scale.z <= 0 do return
  rig_piece(b.rig, f.bone, unit, b.group, geometry.transform_mul(f.place, {position, rotation, scale}))
}

@(private = "file")
box :: proc(b: Builder, f: Mount, size, position: [3]f32) {
  piece(b, f, b.units.box, size / 2, position)
}

@(private = "file")
cylinder :: proc(b: Builder, f: Mount, radius, height: f32, position: [3]f32 = {}, rotation := linalg.QUATERNIONF32_IDENTITY) {
  piece(b, f, b.units.cylinder, {radius, height, radius}, position + linalg.mul(rotation, [3]f32{0, height / 2, 0}), rotation)
}

@(private = "file")
jaw_width :: proc(d: Dims) -> f32 {
  return d.jaw + 2 * d.lug_t + 2 * d.clr
}

@(private = "file")
sideways :: proc() -> quaternion128 {
  return linalg.quaternion_angle_axis_f32(-math.PI / 2, {0, 0, 1})
}

@(private = "file")
lug :: proc(b: Builder, f: Mount, d: Dims, thickness, x, up: f32) {
  piece(b, f, b.units.cylinder, {d.lug_d / 2, thickness - 0.002, d.lug_d / 2}, {x, 0, 0}, sideways())
  box(b, f, {thickness, d.shank, d.lug_d}, {x, up * d.shank / 2, 0})
}

@(private = "file")
hinge_base :: proc(b: Builder, f: Mount, d: Dims, up: f32) {
  width := (jaw_width(d) if up > 0 else d.jaw) + 2 * d.lug_t
  y := up * (d.shank + d.flange_t / 2)
  plate := d.plate[0 if up > 0 else 1]
  if d.round_top if up > 0 else d.round_bottom do cylinder(b, f, plate if plate > 0 else math.hypot(width, d.lug_d) / 2, d.flange_t, {0, y - d.flange_t / 2, 0})
  else do box(b, f, {width, d.flange_t, d.lug_d}, {0, y, 0})
}

@(private = "file")
hinge_female :: proc(b: Builder, f: Mount, d: Dims) {
  x := jaw_width(d) / 2 + d.lug_t / 2
  lug(b, f, d, d.lug_t, -x, 1)
  lug(b, f, d, d.lug_t, x, 1)
  hinge_base(b, f, d, 1)
  half := jaw_width(d) / 2 + d.lug_t + math.max(0.005, d.pin_out)
  piece(b, f, b.units.cylinder, {d.pin_r, 2 * half, d.pin_r}, {}, sideways())
}

@(private = "file")
hinge_male :: proc(b: Builder, f: Mount, d: Dims) {
  lug(b, f, d, d.jaw + 2 * d.lug_t, 0, -1)
  hinge_base(b, f, d, -1)
}

@(private = "file")
bare_pin :: proc(b: Builder, f: Mount, d: Dims) {
  piece(b, f, b.units.cylinder, {d.pin_r, 2 * (d.jaw / 2 + d.pin_out), d.pin_r}, {}, sideways())
}

// the cardan's spider: a block filling the parent yoke's jaw along x and the child's along z, with the child's pin
// through it
@(private = "file")
cardan_spider :: proc(b: Builder, f: Mount, d: Dims) {
  box(b, f, {d.jaw + 2 * d.lug_t, d.lug_d * 0.8, d.jaw}, {})
  half := d.jaw / 2 + d.lug_t + math.max(0.005, d.pin_out)
  across := linalg.quaternion_angle_axis_f32(math.PI / 2, {1, 0, 0})
  piece(b, f, b.units.cylinder, {d.pin_r, 2 * half, d.pin_r}, {}, across)
}

// the cardan's child yoke: two lugs straddling the spider, closed by a base
@(private = "file")
cardan_yoke :: proc(b: Builder, f: Mount, d: Dims) {
  x := d.jaw / 2 + d.lug_t / 2
  lug(b, f, d, d.lug_t, -x, -1)
  lug(b, f, d, d.lug_t, x, -1)
  hinge_base(b, f, d, -1)
}

@(private = "file")
ball_female :: proc(b: Builder, f: Mount, d: Dims) {
  drop := d.ball_r * 0.55
  cylinder(b, f, d.flange_w / 2, d.flange_t, {0, -drop - d.flange_t, 0})
  cylinder(b, f, d.socket_r, drop, {0, -drop, 0})
}

@(private = "file")
ball_male :: proc(b: Builder, f: Mount, d: Dims) {
  top := d.ball_r + d.stud_len
  piece(b, f, b.units.sphere, {d.ball_r, d.ball_r, d.ball_r})
  cylinder(b, f, d.stud_r, top)
  cylinder(b, f, d.flange_w * 0.375, d.flange_t, {0, top, 0})
}
