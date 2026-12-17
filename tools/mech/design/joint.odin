package design

import "../../../mjolnir/geometry"
import "../../../mjolnir/mech"
import "core:math"
import "core:math/linalg"

// Joint kinds: how a part turns or slides on what holds it, as frames and nothing drawn. Its look is shapes of the part
// riding those frames (Shape.ride).
//
//   HINGE   turns about x.
//   PIN     turns about x.
//   CARDAN  a universal joint: turns about x, then about z through the same point.
//   BALL    turns about x, y, z.
//   PIVOT   a turntable: turns about y.
//   DISC    two turntables and a pin in series: spins on the socket (y), swings on the pin (x) with its rest quarter-
//           turned, and spins the part (y) `gap[1]` further on. The part leaves the socket sideways, along the
//           socket's -z: a shoulder's or a hip's.
//   SLIDE   moves along x, y, z.
JointKind :: enum u8 {
  HINGE,
  PIN,
  CARDAN,
  BALL,
  PIVOT,
  SLIDE,
  DISC,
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

// JOINT_FACES are, per kind, the face a joint bolts onto its socket with and the face its part bolts onto, in the
// joint's frames, `gap` 1 away from the pivot along their normals (a disc's part bolts on at its last frame's origin).
@(rodata)
JOINT_FACES := [JointKind][2]geometry.Face {
  .HINGE  = {{{0, 1, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -1, 0}, {0, -1, 0}, {1, 0, 0}}},
  .PIN    = {{{0, 1, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -1, 0}, {0, -1, 0}, {1, 0, 0}}},
  // the child's yoke is a quarter turn about y from the parent's, so its x runs along the parent's z
  .CARDAN = {{{0, 1, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -1, 0}, {0, -1, 0}, {0, 0, 1}}},
  .BALL   = {{{0, -1, 0}, {0, -1, 0}, {0, 0, 1}}, {{0, 1, 0}, {0, 1, 0}, {0, 0, 1}}},
  .PIVOT  = {{{0, 1, 0}, {0, 1, 0}, {1, 0, 0}}, {{0, -1, 0}, {0, -1, 0}, {1, 0, 0}}},
  .SLIDE  = {{{}, {0, 1, 0}, {1, 0, 0}}, {{}, {0, -1, 0}, {1, 0, 0}}},
  .DISC   = {{{0, 1, 0}, {0, 1, 0}, {1, 0, 0}}, {{}, {0, -1, 0}, {1, 0, 0}}},
}

// joint_mounts are JOINT_FACES with the pivot `gap[0]` from the socket and `gap[1]` from the part.
joint_mounts :: proc(kind: JointKind, gap: [2]f32) -> (a, c: geometry.Face) {
  a, c = JOINT_FACES[kind][0], JOINT_FACES[kind][1]
  a.position *= gap[0]
  c.position *= gap[1]
  return
}

// Kind is how one bone of a joint moves: turning about its x (PIN) or y (SPIN), about x, y, z (BALL), or sliding along
// x, y, z (SLIDE).
@(private)
Kind :: enum u8 {
  PIN,
  SPIN,
  BALL,
  SLIDE,
}

@(private)
KIND_AXES := [Kind][]mech.Axis {
  .PIN   = {.ROTATE_X},
  .SPIN  = {.ROTATE_Y},
  .BALL  = {.ROTATE_X, .ROTATE_Y, .ROTATE_Z},
  .SLIDE = {.MOVE_X, .MOVE_Y, .MOVE_Z},
}

// frame adds a bone at `rest` on `parent` moving as `kind`, its k-th channel held in lo[k]..hi[k] as the joint's own
// values, taken `turn[k]` times: a mirrored side's channel is the same motion turning the other way, so its stops are
// turned too.
@(private)
frame :: proc(m: ^Body, parent: int, kind: Kind, rest: geometry.Transform, turn: [3]f32, lo, hi: [3]f32) -> int {
  bone := mech.rig_bone(&m.rig, "", parent, linalg.matrix4_from_trs_f32(rest.position, rest.rotation, 1))
  for axis, k in KIND_AXES[kind] {
    a, b := turn[k] * lo[k], turn[k] * hi[k]
    free := lo[k] >= hi[k]
    mech.rig_channel(&m.rig, bone, axis, 0 if free else min(a, b), 0 if free else max(a, b))
    append(&m.turns, turn[k])
  }
  return bone
}

// joint_add bolts joint `j` onto `socket` of `parent`: the bones it turns on, its pivot `j.gap[0]` off the socket. `turn`
// is each value's sign (a mirrored side turns the other way). It returns the mount the next joint or the part bolts onto
// (with the part's own face) and the first of the joint's bones.
joint_add :: proc(m: ^Body, parent: Mount, socket: geometry.Face, j: PartJoint, turn: [3]f32) -> (out: Mount, first: int) {
  a, c := joint_mounts(j.kind, j.gap)
  female := geometry.transform_mul(parent.place, geometry.seat(socket, a))
  place := geometry.Transform{female.position, female.rotation, 1}
  bone := parent.bone
  switch j.kind {
  case .HINGE, .PIN:
    first = frame(m, bone, .PIN, place, turn, {j.min[0], 0, 0}, {j.max[0], 0, 0})
  case .CARDAN:
    first = frame(m, bone, .PIN, place, turn, {j.min[0], 0, 0}, {j.max[0], 0, 0})
    quarter := geometry.Transform{{}, linalg.quaternion_angle_axis_f32(math.PI / 2, {0, 1, 0}), 1}
    frame(m, first, .PIN, quarter, {turn[1], 1, 1}, {j.min[2], 0, 0}, {j.max[2], 0, 0})
  case .PIVOT:
    first = frame(m, bone, .SPIN, place, turn, {j.min[1], 0, 0}, {j.max[1], 0, 0})
  case .DISC:
    first = frame(m, bone, .SPIN, place, turn, {j.min[1], 0, 0}, {j.max[1], 0, 0})
    quarter := geometry.Transform{{}, linalg.quaternion_angle_axis_f32(math.PI / 2, {1, 0, 0}), 1}
    pin := frame(m, first, .PIN, quarter, {turn[1], 1, 1}, {j.min[0], 0, 0}, {j.max[0], 0, 0})
    frame(m, pin, .SPIN, {{0, -j.gap[1], 0}, linalg.QUATERNIONF32_IDENTITY, 1}, {turn[2], 1, 1}, {j.min[2], 0, 0}, {j.max[2], 0, 0})
  case .BALL:
    first = frame(m, bone, .BALL, place, turn, j.min, j.max)
  case .SLIDE:
    first = frame(m, bone, .SLIDE, place, turn, j.min, j.max)
  }
  return {len(m.rig.bones) - 1, geometry.seat(c, PART_FACE)}, first
}

// PART_FACE is where a part sits on what holds it: its origin, +y toward the joint, +x forward.
PART_FACE :: geometry.Face{{}, {0, 1, 0}, {1, 0, 0}}
