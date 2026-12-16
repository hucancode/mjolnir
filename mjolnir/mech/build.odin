package mech

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "../animation"
import "../geometry"

UnitKey :: struct {
  unit:  Unit,
  param: f32,
}

Channel :: struct {
  name:         string,
  first, count: int,
}

// Shaped is the pieces `first..<first+count` of the rig made of the shapes of the part placed as `name`; the pieces before them are its joints' hardware.
Shaped :: struct {
  name:         string,
  first, count: int,
}

Body :: struct {
  rig:      Rig,
  frame_names: [dynamic]string,
  units:    [dynamic]UnitKey,
  channels: [dynamic]Channel,
  legs:     [dynamic]Leg,
  followers: [dynamic][2]int,
  shapes:   [dynamic]Shaped,
}

body_destroy :: proc(m: ^Body) {
  for c in m.channels do delete(c.name)
  for n in m.frame_names do delete(n)
  for s in m.shapes do delete(s.name)
  delete(m.shapes)
  delete(m.frame_names)
  rig_destroy(&m.rig)
  delete(m.units)
  delete(m.channels)
  delete(m.legs)
  delete(m.followers)
}

@(private)
unit_of :: proc(m: ^Body, u: Unit, param: f32) -> int {
  key := UnitKey{u, param}
  for k, i in m.units do if k == key do return i
  append(&m.units, key)
  return len(m.units) - 1
}

@(private)
piece_add :: proc(m: ^Body, on: int, u: Unit, param: f32, glow: bool, place: geometry.Transform) {
  rig_piece(&m.rig, on, unit_of(m, u, param), len(m.rig.groups) - 1, place, glow = 1 if glow else 0)
}

@(private)
hardware_units :: proc(m: ^Body) -> Hardware {
  return {box = unit_of(m, .BOX, 0), cylinder = unit_of(m, .CYLINDER, 0), sphere = unit_of(m, .SPHERE, 0)}
}

@(private)
girth :: proc(p: Part) -> f32 {
  if len(p.shapes) == 0 do return math.INF_F32
  lo, hi := [3]f32{math.INF_F32, math.INF_F32, math.INF_F32}, [3]f32{-math.INF_F32, -math.INF_F32, -math.INF_F32}
  for s in p.shapes {
    centre, _, size := shape_place(p, s)
    for k in 0 ..< 3 {
      at, half := centre[k], size[k] / 2
      lo[k], hi[k] = min(lo[k], at - half), max(hi[k], at + half)
      if s.mirror == .X && k == 0 do lo[0], hi[0] = min(lo[0], -at - half), max(hi[0], -at + half)
    }
  }
  return min(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z)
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
  seat(&out)
  return out
}

shape_place :: proc(p: Part, s: Shape) -> (position: [3]f32, rotation: quaternion128, size: [3]f32) {
  rotation = animation.joint_euler(s.rotation)
  if !s.stretch do return s.position, rotation, s.size
  return s.position + {0, p.length / 2, 0}, rotation, s.size + {0, p.length, 0}
}

unit_scale :: proc(u: Unit, size: [3]f32) -> [3]f32 {
  switch u {
  case .BOX, .WEDGE, .SPHERE, .PILL_RING:
  case .CYLINDER, .HALF_CYLINDER, .QUARTER_CYLINDER, .CONE:
    return {size.x / 2, size.y, size.z / 2}
  }
  return size / 2
}

// twin_of is the left place the right place `i` mirrors: the same part held the same way by the left twin of its holder.
@(private)
twin_of :: proc(places: []Place, i: int, twins: []int) -> int {
  p := places[i]
  holder := twins[p.parent] if places[p.parent].side == .R else p.parent
  for j in 0 ..< i do if places[j].inst == p.inst && places[j].copy == p.copy && places[j].at == p.at && places[j].side == .L && places[j].parent == holder do return j
  return -1
}

@(private)
mount_world :: proc(rig: Rig, f: Mount) -> (rotation: matrix[3, 3]f32, position: [3]f32) {
  world := make([]Mat, len(rig.frames), context.temp_allocator)
  frames_world(rig, make([]f32, rig.values, context.temp_allocator), 1, world)
  m := world[f.bone] * linalg.matrix4_from_trs_f32(f.place.position, f.place.rotation, 1)
  for r in 0 ..< 3 do for c in 0 ..< 3 do rotation[r, c] = m[r, c]
  return rotation, {m[0, 3], m[1, 3], m[2, 3]}
}

// world_mirror is the reflection in the world across `plane` of the part mounted at `holder`, the plane through the holder's origin.
@(private)
world_mirror :: proc(rig: Rig, holder: Mount, plane: Mirror) -> (out: Mirror) {
  r, t := mount_world(rig, holder)
  out.reflect = r * plane.reflect * linalg.transpose(r)
  out.offset = t - out.reflect * t
  return
}

// mirror_between maps the left part `left`'s frame to the right part `right`'s so that the right is the left reflected by `world`.
@(private)
mirror_between :: proc(rig: Rig, world: Mirror, left, right: Mount) -> (out: Mirror) {
  rl, tl := mount_world(rig, left)
  rr, tr := mount_world(rig, right)
  to := linalg.transpose(rr)
  out.reflect = to * world.reflect * rl
  out.offset = to * (world.reflect * tl + world.offset - tr)
  return
}

model_build :: proc(model: Model) -> (m: Body) {
  places := model_places(model)
    bones := make([][dynamic]int, len(places), context.temp_allocator)
  frames := make([]Mount, len(places), context.temp_allocator)
  mirrors := make([]Mirror, len(places), context.temp_allocator)
  worlds := make([]Mirror, len(places), context.temp_allocator)
  twins := make([]int, len(places), context.temp_allocator)
  for place, i in places {
    inst := model.assembly[place.inst]
    part := sized(model, inst.part, place.scale)
    name := place_name(model, place)
    parent := place.parent
    joints := make([dynamic]int, context.temp_allocator)
    frame: Mount
    socket := SLOT_FACE
    if parent < 0 {
      frame = {rig_frame(&m.rig, -1, .FIXED, {rotation = root_turn(), scale = 1}), {rotation = linalg.quaternion_inverse(root_turn()), scale = 1}}
      append(&m.frame_names, strings.clone("root"))
    } else {
      frame = frames[parent]
      if place.copy == 0 && inst.slot != "" {
        holder := sized(model, model.assembly[places[parent].inst].part, places[parent].scale)
        for s in holder.slots do if s.name == inst.slot do socket = {seat_slot(holder, s, part) + f32(place.at) * s.step, s.normal, s.forward}
      }
    }
    group := rig_group(&m.rig, frame.bone)
    switch {
    case parent >= 0 && places[parent].side == .R:
      socket = mirror_face(mirrors[parent], socket)
    case place.side == .R:
      socket = mirror_face(plane_mirror(slot_of(model, model.assembly[places[parent].inst].part, inst.slot).mirror), socket)
    }
    mirrored := place.side == .R
    fit := min(girth(part), girth(sized(model, model.assembly[places[parent].inst].part, places[parent].scale)) if parent >= 0 else math.INF_F32)
    if fit == math.INF_F32 do fit = 1
    mi := MIRROR_NONE
    if len(part.joints) == 0 {
      frame = {frame.bone, geometry.transform_mul(frame.place, geometry.seat(socket, PART_FACE))}
      if mirrored do mi = face_mirror(SLOT_FACE.forward, SLOT_FACE)
    }
    stack := make([]Joint, len(part.joints), context.temp_allocator)
    for j, k in part.joints do stack[k] = {kind = j.kind, size = 0 if j.bare else joint_size(j.kind, fit * (j.size if j.size > 0 else 1)), min = j.min, max = j.max, extend = j.extend}
    stack_plates(stack)
    for j, k in part.joints {
      if k > 0 do socket = mirror_face(mi, SLOT_FACE) if mirrored else SLOT_FACE
      twist := j.twist + (inst.twist if k == 0 else 0)
      socket = twist_face(socket, -twist if mirrored else twist)
      if mirrored do mi = joint_mirror(j, stack[k].size)
      axes := joint_axes(j.kind)
      count := JOINT_VALUES[j.kind]
      turn := [3]f32{1, 1, 1}
      slide := j.kind == .SLIDE
      for axis, v in axes[:count] do turn[v] = (-1 if mirrored && mi.turn[axis] != slide else 1) * (-1 if j.flip[v] else 1)
      first: int
      frame, first = joint_add({&m.rig, group, hardware_units(&m)}, frame, socket, stack[k], turn)
      for f in first ..= frame.bone do append(&joints, f)
      append(&m.channels, Channel{fmt.aprint(name, ".", j.name, sep = ""), int(m.rig.frames[first].first), count})
      for f in first ..= frame.bone {
        append(&m.frame_names, strings.clone(m.channels[len(m.channels) - 1].name) if first == frame.bone else fmt.aprintf("%s#%d", m.channels[len(m.channels) - 1].name, f - first))
      }
    }
    if part.length != 0 do frame.place = geometry.transform_mul(frame.place, {{0, -part.length, 0}, linalg.QUATERNIONF32_IDENTITY, 1})
    if mirrored {
      twins[i] = twin_of(places, i, twins)
      worlds[i] = worlds[parent] if places[parent].side == .R else world_mirror(m.rig, frames[parent], plane_mirror(slot_of(model, model.assembly[places[parent].inst].part, inst.slot).mirror))
      mirrors[i] = mirror_between(m.rig, worlds[i], frames[twins[i]], frame)
    }
    frames[i] = frame
    bones[i] = joints
    m.rig.groups[group] = {i32(frame.bone), linalg.mul(frame.place.rotation, [3]f32{0, -1, 0})}
    shaped := len(m.rig.pieces)
    defer append(&m.shapes, Shaped{strings.clone(name), shaped, len(m.rig.pieces) - shaped})
    for s in part.shapes {
      at, turn, size := shape_place(part, s)
      for copy in 0 ..= (0 if s.mirror == .NONE else 1) {
        put := geometry.Transform{at, turn, unit_scale(s.unit, size)}
        if copy == 1 do put = mirror_place(plane_mirror(s.mirror), put, s.unit)
        if mirrored do put = mirror_place(mirrors[i], put, s.unit)
        piece_add(&m, frame.bone, s.unit, s.param, s.glow, geometry.transform_mul(frame.place, put))
      }
    }
  }
  legs_build(&m, model, places, bones, frames)
  return
}

@(private)
legs_build :: proc(m: ^Body, model: Model, places: []Place, bones: [][dynamic]int, frames: []Mount) {
  is_leg :: proc(model: Model, places: []Place, i: int) -> bool {return i >= 0 && model.assembly[places[i].inst].leg}
  hips := make([dynamic]int, context.temp_allocator)
  for p, i in places do if is_leg(model, places, i) && !is_leg(model, places, p.parent) do append(&hips, i)
  sides := [Side]int{}
  for i in hips do sides[places[i].side] += 1
  seen := [Side]int{}
  for hip in hips {
    chain := make([dynamic]int, context.temp_allocator)
    last := hip
    for next := hip; next >= 0; {
      append(&chain, ..bones[next][:])
      last = next
      next = -1
      kids := make([dynamic]int, context.temp_allocator)
      for p, i in places do if p.parent == last && is_leg(model, places, i) do append(&kids, i)
      if len(kids) > 0 do next = kids[len(kids) - 1]
      for kid in kids[:max(len(kids) - 1, 0)] do for j in 0 ..< len(bones[next]) do append(&m.followers, [2]int{bones[next][j], bones[kid][j]})
    }
    side := places[hip].side
    phase := pattern_phase(model.pattern, 1 if side == .R else 0, seen[side], sides[side])
    seen[side] += 1
    leg_add(&m.legs, chain[:], len(bones[hip]), frames[last].place.position, phase)
  }
}

channel_find :: proc(m: Body, name: string) -> (Channel, bool) {
  i, ok := channel_index(m, name)
  return m.channels[i] if ok else {}, ok
}

channel_index :: proc(m: Body, name: string) -> (int, bool) {
  for c, i in m.channels do if c.name == name do return i, true
  return -1, false
}


frame_index :: proc(m: Body, name: string) -> (int, bool) {
  for n, i in m.frame_names do if n == name do return i, true
  return -1, false
}

body_rest :: proc(m: Body, values: []f32, allocator := context.temp_allocator) -> []Mat {
  out := make([]Mat, len(m.rig.frames), allocator)
  frames_world(m.rig, values, 1, out)
  return out
}

followers_copy :: proc(m: Body, values: []f32) {
  for f in m.followers {
    src, dst := m.rig.frames[f[0]], m.rig.frames[f[1]]
    for v in 0 ..< KIND_VALUES[src.kind] do values[int(dst.first) + v] = values[int(src.first) + v]
  }
}
