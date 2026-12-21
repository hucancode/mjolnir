#+build !js
package mech

import "core:math/linalg"
import "core:testing"

// a leg hung 2.5 above the ground: a thigh and a shin 1.5 long, turning about x, the knee bent, with a box foot at the end
@(private = "file")
leg :: proc() -> (rig: Rig, foot: Foot) {
  joint := Piece{free = {.ROTATE_X}, lo = {0 = -2}, hi = {0 = 2}}
  thigh, shin, paw := joint, joint, Piece{name = "paw", parent = 2, rest_at = {0, -1.5, 0}, unit = .BOX, size = {0.2, 0.2, 0.2}}
  thigh.name, thigh.parent, thigh.rest_at = "thigh", 0, {0, 2.5, 0}
  shin.name, shin.parent, shin.rest_at, shin.pose = "shin", 1, {0, -1.5, 0}, {0 = 1}
  rig, _, _ = rig_make({{name = "root", parent = -1}, thigh, shin, paw})
  ok: bool
  foot, ok = foot_make(rig, "thigh", "paw")
  assert(ok)
  return
}

@(private = "file")
lowest :: proc(rig: Rig, foot: Foot, values: []f32) -> f32 {
  world := make([]Mat, len(rig.pieces), context.temp_allocator)
  pieces_world(rig, values, IDENTITY, world)
  return foot_height(rig, foot, world)
}

@(test)
test_a_foot_hanging_near_the_ground_is_reached_down_onto_it :: proc(t: ^testing.T) {
  rig, foot := leg()
  defer rig_destroy(&rig)
  defer foot_destroy(&foot)
  values := rig_values(rig)
  defer delete(values)
  testing.expect(t, lowest(rig, foot, values) > 0.05)
  feet_plant(rig, []Foot{foot}, values, IDENTITY, 0.5)
  testing.expect(t, abs(lowest(rig, foot, values)) < 0.02)
}

@(test)
test_a_foot_far_above_the_ground_is_left_as_posed :: proc(t: ^testing.T) {
  rig, foot := leg()
  defer rig_destroy(&rig)
  defer foot_destroy(&foot)
  values := rig_values(rig)
  defer delete(values)
  before := lowest(rig, foot, values)
  feet_plant(rig, []Foot{foot}, values, IDENTITY, 0.05)
  testing.expect(t, abs(lowest(rig, foot, values) - before) < 1e-4)
}

@(test)
test_a_planted_foot_stays_where_it_landed_as_the_body_moves_on :: proc(t: ^testing.T) {
  rig, foot := leg()
  defer rig_destroy(&rig)
  defer foot_destroy(&foot)
  feet := []Foot{foot}
  landed: [3]f32
  for step in 0 ..< 40 {
    values := rig_values(rig)
    defer delete(values)
    root := linalg.matrix4_translate_f32({0, 0, 0.0025 * f32(step)})
    feet_plant(rig, feet, values, root, 0.5)
    world := make([]Mat, len(rig.pieces), context.temp_allocator)
    pieces_world(rig, values, root, world)
    paw := mat_position(world[3])
    if step == 10 do landed = paw
    if step > 10 do testing.expect(t, linalg.length(paw - landed) < 0.05)
  }
}
