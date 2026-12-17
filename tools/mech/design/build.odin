package design

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "../../../mjolnir/animation"
import "../../../mjolnir/geometry"
import "../../../mjolnir/mech"

// Channel is a named run of the rig's channels: a joint's (`place.joint`) or a prop's.
Channel :: struct {
  name:         string,
  first, count: int,
}

// Body is a design being built: its rig, the names of its channel runs, and each channel's turn (-1 on a mirrored side
// whose motion runs the other way), which carries the design's own values (a pose, a clip, a drive) onto the rig's.
Body :: struct {
  rig:      mech.Rig,
  channels: [dynamic]Channel,
  turns:    [dynamic]f32,
}

body_destroy :: proc(m: ^Body) {
  for c in m.channels do delete(c.name)
  for b in m.rig.bones do delete(b.name)
  for d in m.rig.drivers {
    delete(d.expression)
    for v in d.vars do delete(v.name)
  }
  for c in m.rig.clips {
    delete(c.curves)
    delete(c.keys)
  }
  mech.rig_destroy(&m.rig)
  delete(m.channels)
  delete(m.turns)
}

Side :: enum u8 {
  NONE,
  L,
  R,
}

SIDE_PREFIX := [Side]string {
  .NONE = "",
  .L    = "l_",
  .R    = "r_",
}

Place :: struct {
  inst, parent, copy, at, row: int,
  side:                        Side,
  scale:                       f32,
}

@(private)
root_turn :: proc() -> quaternion128 {
  return linalg.quaternion_angle_axis_f32(-math.PI / 2, {1, 0, 0})
}

model_instance :: proc(model: Model, name: string) -> int {
  for x, i in model.assembly do if x.name == name do return i
  return -1
}

model_part :: proc(model: Model, name: string) -> int {
  for p, i in model.parts do if p.name == name do return i
  return -1
}

model_places :: proc(model: Model, allocator := context.temp_allocator) -> []Place {
  out := make([dynamic]Place, allocator)
  ends := make([][dynamic]int, len(model.assembly), context.temp_allocator)
  for inst, i in model.assembly {
    ends[i] = make([dynamic]int, context.temp_allocator)
    p := model_instance(model, inst.parent)
    if p >= i do p = -1
    holders := ends[p][:] if p >= 0 else []int{-1}
    slot := slot_of(model, model.assembly[p].part if p >= 0 else "", inst.slot)
    taper := inst.taper if inst.taper > 0 else 1
    for h in holders {
      held := out[h] if h >= 0 else Place{row = -1, scale = 1}
      sides := []Side{held.side}
      if h >= 0 && held.side == .NONE && slot.mirror != .NONE do sides = {.L, .R}
      for side in sides do for at in 0 ..< max(slot.count, 1) {
        row := at if slot.count > 1 else held.row
        parent := h
        for k in 0 ..< max(inst.repeat, 1) {
          append(&out, Place{i, parent, k, at, row, side, held.scale * math.pow(taper, f32(at + k))})
          parent = len(out) - 1
        }
        append(&ends[i], parent)
      }
    }
  }
  return out[:]
}

place_name :: proc(model: Model, p: Place, allocator := context.temp_allocator) -> string {
  inst := model.assembly[p.inst]
  b := strings.builder_make(context.temp_allocator)
  strings.write_string(&b, SIDE_PREFIX[p.side])
  strings.write_string(&b, inst.name)
  if p.row >= 0 do fmt.sbprintf(&b, "_%d", p.row + 1)
  if inst.repeat > 1 do fmt.sbprintf(&b, "_%d", p.copy + 1)
  return strings.clone(strings.to_string(b), allocator)
}

@(private)
slot_of :: proc(model: Model, part, slot: string) -> Slot {
  k := model_part(model, part)
  if k < 0 || slot == "" do return {}
  for s in model.parts[k].slots do if s.name == slot do return s
  return {}
}

@(private)
sized :: proc(model: Model, name: string, scale: f32) -> Part {
  k := model_part(model, name)
  if k < 0 do return {}
  p := model.parts[k]
  out := Part{p.name, p.length * scale, slice.clone(p.joints, context.temp_allocator), slice.clone(p.slots, context.temp_allocator), slice.clone(p.shapes, context.temp_allocator)}
  for &s in out.slots do s.position, s.step = s.position * scale, s.step * scale
  for &s in out.shapes do s.position, s.size = s.position * scale, s.size * scale
  for &j in out.joints do j.gap *= scale
  return out
}

shape_place :: proc(p: Part, s: Shape) -> (position: [3]f32, rotation: quaternion128, size: [3]f32) {
  rotation = animation.joint_euler(s.rotation)
  if !s.stretch do return s.position, rotation, s.size
  return s.position + {0, p.length / 2, 0}, rotation, s.size + {0, p.length, 0}
}

// twin_of is the left place the right place `i` mirrors: the same part held the same way by the left twin of its holder.
@(private)
twin_of :: proc(places: []Place, i: int, twins: []int) -> int {
  p := places[i]
  holder := twins[p.parent] if places[p.parent].side == .R else p.parent
  for j in 0 ..< i do if places[j].inst == p.inst && places[j].copy == p.copy && places[j].at == p.at && places[j].side == .L && places[j].parent == holder do return j
  return -1
}

// bone_rest is bone i's rest as a transform.
@(private)
bone_rest :: proc(rig: mech.Rig, i: int) -> geometry.Transform {
  position, rotation, _ := geometry.decompose_matrix(transmute(mech.Mat)rig.bones[i].rest)
  return {position, rotation, 1}
}

@(private)
mount_world :: proc(rig: mech.Rig, f: Mount) -> (rotation: matrix[3, 3]f32, position: [3]f32) {
  world := make([]mech.Mat, len(rig.bones), context.temp_allocator)
  mech.bones_world(rig, make([]f32, len(rig.channels), context.temp_allocator), 1, world)
  m := world[f.bone] * linalg.matrix4_from_trs_f32(f.place.position, f.place.rotation, 1)
  for r in 0 ..< 3 do for c in 0 ..< 3 do rotation[r, c] = m[r, c]
  return rotation, {m[0, 3], m[1, 3], m[2, 3]}
}

// world_mirror is the reflection in the world across `plane` of the part mounted at `holder`, the plane through the holder's origin.
@(private)
world_mirror :: proc(rig: mech.Rig, holder: Mount, plane: Mirror) -> (out: Mirror) {
  r, t := mount_world(rig, holder)
  out.reflect = r * plane.reflect * linalg.transpose(r)
  out.offset = t - out.reflect * t
  return
}

// mirror_between maps the left part `left`'s frame to the right part `right`'s so that the right is the left reflected by `world`.
@(private)
mirror_between :: proc(rig: mech.Rig, world: Mirror, left, right: Mount) -> (out: Mirror) {
  rl, tl := mount_world(rig, left)
  rr, tr := mount_world(rig, right)
  to := linalg.transpose(rr)
  out.reflect = to * world.reflect * rl
  out.offset = to * (world.reflect * tl + world.offset - tr)
  return
}

// build makes the flat rig of `model`: every place's joints as bones and channels named `place.joint` (`#k` for a
// joint's k-th bone), its shapes as nodes, its props as control bones, its drives as drivers, the design's pose as the
// channels' bases and its clips keyed on the rig's bones. What it cannot make it reports (log.warn) and leaves out.
build :: proc(model: Model) -> (m: Body) {
  places := model_places(model)
  frames := make([]Mount, len(places), context.temp_allocator)
  mirrors := make([]Mirror, len(places), context.temp_allocator)
  worlds := make([]Mirror, len(places), context.temp_allocator)
  twins := make([]int, len(places), context.temp_allocator)
  for place, i in places {
    inst := model.assembly[place.inst]
    part := sized(model, inst.part, place.scale)
    name := place_name(model, place)
    parent := place.parent
    frame: Mount
    socket := SLOT_FACE
    if parent < 0 {
      frame = {mech.rig_bone(&m.rig, strings.clone("root"), -1, linalg.matrix4_from_quaternion_f32(root_turn())), {rotation = linalg.quaternion_inverse(root_turn()), scale = 1}}
    } else {
      frame = frames[parent]
      if place.copy == 0 && inst.slot != "" {
        holder := sized(model, model.assembly[places[parent].inst].part, places[parent].scale)
        for s in holder.slots do if s.name == inst.slot do socket = {s.position + f32(place.at) * s.step, s.normal, s.forward}
      }
    }
    switch {
    case parent >= 0 && places[parent].side == .R:
      socket = mirror_face(mirrors[parent], socket)
    case place.side == .R:
      socket = mirror_face(plane_mirror(slot_of(model, model.assembly[places[parent].inst].part, inst.slot).mirror), socket)
    }
    mirrored := place.side == .R
    mi := MIRROR_NONE
    if len(part.joints) == 0 {
      frame = {frame.bone, geometry.transform_mul(frame.place, geometry.seat(socket, PART_FACE))}
      if mirrored do mi = face_mirror(SLOT_FACE.forward, SLOT_FACE)
    }
    holder := frame
    stack_first := -1
    for j, k in part.joints {
      if k > 0 do socket = mirror_face(mi, SLOT_FACE) if mirrored else SLOT_FACE
      twist := j.twist + (inst.twist if k == 0 else 0)
      socket = twist_face(socket, -twist if mirrored else twist)
      if mirrored do mi = joint_mirror(j)
      axes := joint_axes(j.kind)
      count := JOINT_VALUES[j.kind]
      turn := [3]f32{1, 1, 1}
      slide := j.kind == .SLIDE
      for axis, v in axes[:count] do turn[v] = (-1 if mirrored && mi.turn[axis] != slide else 1) * (-1 if j.flip[v] else 1)
      first: int
      channel := len(m.rig.channels)
      frame, first = joint_add(&m, frame, socket, j, turn)
      if k == 0 do stack_first = first
      joint := fmt.aprint(name, ".", j.name, sep = "")
      append(&m.channels, Channel{joint, channel, count})
      for f in first ..= frame.bone do m.rig.bones[f].name = strings.clone(joint) if first == frame.bone else fmt.aprintf("%s#%d", joint, f - first)
    }
    if part.length != 0 do frame.place = geometry.transform_mul(frame.place, {{0, -part.length, 0}, linalg.QUATERNIONF32_IDENTITY, 1})
    if mirrored {
      twins[i] = twin_of(places, i, twins)
      worlds[i] = worlds[parent] if places[parent].side == .R else world_mirror(m.rig, frames[parent], plane_mirror(slot_of(model, model.assembly[places[parent].inst].part, inst.slot).mirror))
      mirrors[i] = mirror_between(m.rig, worlds[i], frames[twins[i]], frame)
    }
    frames[i] = frame
    for s in part.shapes {
      at, turn, size := shape_place(part, s)
      on := ride_mount(m.rig, frame, holder, stack_first, s.ride)
      for copy in 0 ..= (0 if s.mirror == .NONE else 1) {
        put := geometry.Transform{at, turn, mech.unit_scale(s.unit, size)}
        if copy == 1 do put = mirror_place(plane_mirror(s.mirror), put, s.unit)
        if mirrored && s.ride == 0 do put = mirror_place(mirrors[i], put, s.unit)
        seat := geometry.transform_mul(on.place, put)
        mech.rig_node(&m.rig, on.bone, s.unit, linalg.matrix4_from_trs_f32(seat.position, seat.rotation, seat.scale), s.param, 1 if s.glow else 0)
      }
    }
  }
  rigging_add(&m, model, places, frames)
  pose_add(&m, model.pose)
  for clip in model.clips do clip_add(&m, clip)
  stops_check(m)
  return
}

NEAR_LOCKED :: 0.01

// stops_check warns of a channel whose stops leave it almost no travel without locking it: a stop range that narrow is
// usually a unit mistake, and the drives and clips that use it silently stall.
@(private)
stops_check :: proc(m: Body) {
  for c in m.rig.channels {
    range := c.hi - c.lo
    if range > 0 && range < NEAR_LOCKED do log.warnf("mech: %s: stops allow %v of travel on %v", m.rig.bones[c.bone].name, range, c.axis)
  }
}

// ride_mount is where a shape riding `ride` sits: 0 the part (`own`), 1 what holds it at the pivot of its first joint
// (`holder`, its first bone `first`), 1+k the part's k-th joint bone, and -k what holds the part's k-th bone at that
// bone's pivot (the previous joint's last bone, for a joint stacked on another).
@(private)
ride_mount :: proc(rig: mech.Rig, own, holder: Mount, first: int, ride: i32) -> Mount {
  switch {
  case ride == 0 || first < 0:
    return own
  case ride == 1:
    return {holder.bone, bone_rest(rig, first)}
  case ride < 0:
    k := first - int(ride) - 1
    return {int(rig.bones[k].parent), bone_rest(rig, k)}
  }
  return {first + int(ride) - 2, geometry.TRANSFORM_IDENTITY}
}

channel_find :: proc(m: Body, name: string) -> (Channel, bool) {
  for c in m.channels do if c.name == name do return c, true
  return {}, false
}

// pose_add adds `pose` to the bases of the channels it names, each value the joint's own.
@(private)
pose_add :: proc(m: ^Body, pose: []Amount) {
  for a in pose {
    c, ok := channel_find(m^, a.name)
    if !ok {
      log.warnf("mech: the pose moves %q, which is no channel", a.name)
      continue
    }
    for v, k in a.values[:min(len(a.values), c.count)] do m.rig.channels[c.first + k].base += v * m.turns[c.first + k]
  }
}

// clip_add adds `clip` to the rig, each curve keyed on the bone and axis of the channel it moves. Keys hold the raw
// values Blender shows, so they carry over unchanged.
@(private)
clip_add :: proc(m: ^Body, clip: Clip) {
  curves := make([dynamic]mech.Curve)
  keys := make([dynamic]mech.Key)
  for c in clip.curves {
    channel := -1
    if c.component == .VALUE {
      if prop, ok := channel_find(m^, c.joint); ok do channel = prop.first
    } else if bone, ok := mech.bone_find(m.rig, c.joint); ok {
      channel, _ = mech.channel_find(m.rig, bone, mech.Axis(c.component))
    }
    if channel < 0 {
      log.warnf("mech: clip %q moves %q by %v, which the rig has no channel for", clip.name, c.joint, c.component)
      continue
    }
    first := len(keys)
    append(&keys, ..clip.keys[c.first:c.first + c.count])
    target := m.rig.channels[channel]
    append(&curves, mech.Curve{m.rig.bones[target.bone].name, target.axis, i32(first), c.count, c.extrapolation, c.smoothing, c.before, c.after, c.before_cycles, c.after_cycles})
  }
  append(&m.rig.clips, mech.Clip{clip.name, clip.fps, clip.fps_base, clip.range, curves[:], keys[:]})
}
