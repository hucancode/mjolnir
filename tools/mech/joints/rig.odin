package joints

import "core:fmt"
import "core:strings"
import "../../../mjolnir/animation"
import "core:math/linalg"
import "../../../mjolnir/geometry"
import "../../../mjolnir/mech"

// joint_rig is joint `j` bolted onto `socket` of a holder bone, the rig's bone 0 at rest at the origin: the joint's
// bones and channels, named `j.name` (`j.name#k` for its k-th bone of several), and, when `j.size` is set, the hardware
// of `look` dressing them, the joint's gap the hardware's. Its bone names are the caller's to delete.
joint_rig :: proc(j: Joint, socket: geometry.Face, look: Hardware) -> (rig: mech.Rig) {
  joint := j
  shapes: []Shape
  if j.size > 0 {
    spec := look
    spec.kind, spec.size, spec.min, spec.max, spec.extend, spec.holder, spec.first = j.kind, j.size, j.min, j.max, j.extend, 1, 2
    joint.gap = hardware_gap(spec)
    shapes = hardware_shapes(spec, context.temp_allocator)
  }
  holder := Mount{mech.rig_bone(&rig, strings.clone("holder"), -1), geometry.TRANSFORM_IDENTITY}
  part, first := joint_add(&rig, holder, socket, joint)
  for bone in first ..= part.bone do rig.bones[bone].name = strings.clone(j.name) if first == part.bone else fmt.aprintf("%s#%d", j.name, bone - first)
  for s in shapes {
    on := ride_mount(rig, part, holder, first, s.ride)
    seat := geometry.transform_mul(on.place, {s.position, animation.joint_euler(s.rotation), mech.unit_scale(s.unit, s.size)})
    mech.rig_node(&rig, on.bone, s.unit, linalg.matrix4_from_trs_f32(seat.position, seat.rotation, seat.scale))
  }
  return
}

// ride_mount is where a shape riding `ride` sits: 0 the part (`own`), 1 what holds it at the pivot of its first joint
// (`holder`, its first bone `first`), 1+k the joint's k-th bone, and -k what holds the joint's k-th bone at that bone's pivot.
@(private)
ride_mount :: proc(rig: mech.Rig, own, holder: Mount, first: int, ride: i32) -> Mount {
  switch {
  case ride == 0:
    return own
  case ride == 1:
    return {holder.bone, bone_rest(rig, first)}
  case ride < 0:
    k := first - int(ride) - 1
    return {int(rig.bones[k].parent), bone_rest(rig, k)}
  }
  return {first + int(ride) - 2, geometry.TRANSFORM_IDENTITY}
}

@(private)
bone_rest :: proc(rig: mech.Rig, i: int) -> geometry.Transform {
  position, rotation, _ := geometry.decompose_matrix(transmute(mech.Mat)rig.bones[i].rest)
  return {position, rotation, 1}
}
