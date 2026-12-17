#+private
package design

import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:testing"
import "../../../mjolnir/geometry"
import "../../../mjolnir/mech"

TORSO := Part {
  name   = "torso",
  slots  = {{name = "shoulder", position = {1, 0, 0}, normal = {1, 0, 0}, forward = {0, 0, 1}, mirror = .X}},
  shapes = {{unit = .BOX, size = {1.6, 1, 1}}},
}

ARM := Part {
  name   = "arm",
  joints = {{name = "bend", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}}},
  shapes = {{unit = .BOX, position = {0, -0.5, 0.2}, size = {0.4, 1, 0.4}}},
}

two_armed :: proc(torso: Rigging = {}, arm: Rigging = {}) -> Model {
  return Model {
    parts = slice.clone([]Part{TORSO, ARM}, context.temp_allocator),
    assembly = slice.clone([]Instance{{name = "torso", part = "torso", rig = torso}, {name = "arm", part = "arm", parent = "torso", slot = "shoulder", rig = arm}}, context.temp_allocator),
  }
}

// placed is where the nodes of `m` are at `values`, drivers run.
placed :: proc(m: Body, values: []f32) -> []mech.Mat {
  mech.rig_drive(m.rig, values)
  world := make([]mech.Mat, len(m.rig.bones), context.temp_allocator)
  out := make([]mech.Mat, len(m.rig.nodes), context.temp_allocator)
  mech.bones_world(m.rig, values, mech.IDENTITY, world)
  mech.nodes_world(m.rig, world, out)
  return out
}

centre :: proc(m: Body, nodes: []mech.Mat, bone: string) -> (at: [3]f32) {
  b, _ := mech.bone_find(m.rig, bone)
  for n, k in m.rig.nodes do if int(n.bone) == b do at = mech.mat_position(nodes[k])
  return
}

reflects :: proc(left, right: [3]f32) -> bool {
  return linalg.length(left - {-right.x, right.y, right.z}) < 1e-4
}

value_at :: proc(m: Body, name: string) -> int {
  c, _ := channel_find(m, name)
  return c.first
}

@(test)
test_a_mirrored_slot_grows_a_part_on_each_side_named_by_side :: proc(t: ^testing.T) {
  m := build(two_armed())
  defer body_destroy(&m)
  _, left := mech.bone_find(m.rig, "l_arm.bend")
  _, right := mech.bone_find(m.rig, "r_arm.bend")
  testing.expect(t, left && right, "a bone per side, named side_instance.joint")
  testing.expect(t, reflects(centre(m, placed(m, mech.rig_values(m.rig, context.temp_allocator)), "l_arm.bend"), centre(m, placed(m, mech.rig_values(m.rig, context.temp_allocator)), "r_arm.bend")))
}

@(test)
test_a_joint_of_several_bones_numbers_them :: proc(t: ^testing.T) {
  model := two_armed()
  model.parts[1].joints = slice.clone([]PartJoint{{name = "shoulder", kind = .CARDAN, min = {-1, 0, -1}, max = {1, 0, 1}}}, context.temp_allocator)
  m := build(model)
  defer body_destroy(&m)
  first, _ := mech.bone_find(m.rig, "l_arm.shoulder#0")
  second, _ := mech.bone_find(m.rig, "l_arm.shoulder#1")
  testing.expect_value(t, int(m.rig.bones[second].parent), first)
}

// A turntable on the right turns the other way for the same motion, so its stops are the left's turned: posed at the
// left's far stop, it reaches the reflection.
@(test)
test_a_mirrored_side_reaches_the_reflection_of_the_left_at_its_stops :: proc(t: ^testing.T) {
  model := two_armed()
  model.parts[1].joints = slice.clone([]PartJoint{{name = "bend", kind = .PIVOT, min = {0, -0.2, 0}, max = {0, 1, 0}}}, context.temp_allocator)
  model.pose = {{name = "l_arm.bend", values = {1}}, {name = "r_arm.bend", values = {1}}}
  m := build(model)
  defer body_destroy(&m)
  testing.expect_value(t, m.rig.channels[value_at(m, "r_arm.bend")].base, -1)
  nodes := placed(m, mech.rig_values(m.rig, context.temp_allocator))
  testing.expect(t, reflects(centre(m, nodes, "l_arm.bend"), centre(m, nodes, "r_arm.bend")))
}

@(test)
test_a_flipped_joint_turns_the_other_way_for_a_positive_value :: proc(t: ^testing.T) {
  plain := two_armed()
  plain.pose = {{name = "l_arm.bend", values = {-0.5}}}
  flipped := two_armed()
  flipped.parts[1].joints = slice.clone([]PartJoint{{name = "bend", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, flip = {true, false, false}}}, context.temp_allocator)
  flipped.pose = {{name = "l_arm.bend", values = {0.5}}}
  a, b := build(plain), build(flipped)
  defer body_destroy(&a)
  defer body_destroy(&b)
  testing.expect_value(t, centre(a, placed(a, mech.rig_values(a.rig, context.temp_allocator)), "l_arm.bend"), centre(b, placed(b, mech.rig_values(b.rig, context.temp_allocator)), "l_arm.bend"))
}

@(test)
test_a_mirrored_hand_below_a_cardan_is_the_world_reflection_of_the_left_one :: proc(t: ^testing.T) {
  arm := Part {
    name   = "arm",
    joints = {{name = "wrist", kind = .CARDAN}, {name = "twist", kind = .PIVOT}},
    slots  = {{name = "hand", position = {0, -1, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}}},
    shapes = {{unit = .BOX, position = {0, -0.5, 0}, size = {0.4, 1, 0.4}}},
  }
  hand := Part {
    name   = "hand",
    shapes = {{unit = .BOX, position = {0.15, -0.2, 0.3}, size = {0.2, 0.2, 0.2}}},
  }
  model := Model {
    parts    = slice.clone([]Part{TORSO, arm, hand}, context.temp_allocator),
    assembly = slice.clone([]Instance{{name = "torso", part = "torso"}, {name = "arm", part = "arm", parent = "torso", slot = "shoulder"}, {name = "hand", part = "hand", parent = "arm", slot = "hand"}}, context.temp_allocator),
  }
  m := build(model)
  defer body_destroy(&m)
  nodes := placed(m, mech.rig_values(m.rig, context.temp_allocator))
  left, right := centre(m, nodes, "l_arm.twist"), centre(m, nodes, "r_arm.twist")
  testing.expect(t, reflects(left, right), "the right hand sits where the left one reflects across the torso's plane")
  testing.expect(t, abs(left.z) > 0.1, "the hand is off the torso's plane along an axis the reflection leaves alone")
}

@(test)
test_a_shape_riding_the_holder_is_a_node_of_the_holders_bone :: proc(t: ^testing.T) {
  model := two_armed()
  model.parts[1].shapes = slice.clone([]Shape{{unit = .SPHERE, size = {0.2, 0.2, 0.2}, ride = 1}, {unit = .BOX, size = {0.2, 0.2, 0.2}}}, context.temp_allocator)
  m := build(model)
  defer body_destroy(&m)
  arm, _ := mech.bone_find(m.rig, "l_arm.bend")
  for n in m.rig.nodes do if n.unit == .SPHERE do testing.expect_value(t, int(n.bone), int(m.rig.bones[arm].parent))
}

// A prop is the turn of a control bone; a drive that reads it is a driver, set and read in the design's values, so
// a prop that lifts both arms lifts them as mirror images.
@(test)
test_a_drive_reading_a_prop_moves_both_sides_as_mirror_images :: proc(t: ^testing.T) {
  model := two_armed({props = {{name = "lift", value = 0.25}}}, {drives = {{target = "arm.bend", expression = "2 * k", vars = {{name = "k", value = "torso.lift"}}}}})
  m := build(model)
  defer body_destroy(&m)
  control, found := mech.bone_find(m.rig, "torso.lift")
  testing.expect(t, found, "the prop is a control bone named place.prop")
  lift, _ := mech.channel_find(m.rig, control, .ROTATE_X)
  values := mech.rig_values(m.rig, context.temp_allocator)
  testing.expect_value(t, values[lift], 0.25)
  nodes := placed(m, values)
  testing.expect_value(t, values[value_at(m, "l_arm.bend")], 0.5)
  testing.expect(t, reflects(centre(m, nodes, "l_arm.bend"), centre(m, nodes, "r_arm.bend")))
}

@(test)
test_a_drive_reads_the_place_of_another_instance_on_its_own_side :: proc(t: ^testing.T) {
  model := two_armed({}, {props = {{name = "mine", value = 0}}, drives = {{target = "arm.mine", expression = "b", vars = {{name = "b", value = "arm.bend"}}}}})
  model.pose = {{name = "l_arm.bend", values = {1}}, {name = "r_arm.bend", values = {-1}}}
  m := build(model)
  defer body_destroy(&m)
  values := mech.rig_values(m.rig, context.temp_allocator)
  mech.rig_drive(m.rig, values)
  testing.expect_value(t, values[value_at(m, "l_arm.mine")], 1)
  testing.expect_value(t, values[value_at(m, "r_arm.mine")], -1)
}

@(test)
test_a_repeated_instance_tells_its_drive_which_copy_it_is :: proc(t: ^testing.T) {
  model := two_armed({}, {drives = {{target = "arm.bend", expression = "(copy + 1) / copies"}}})
  model.assembly[1].repeat = 3
  slots := slice.clone(model.parts[0].slots, context.temp_allocator)
  slots[0].mirror = .NONE
  model.parts[0].slots = slots
  m := build(model)
  defer body_destroy(&m)
  values := mech.rig_values(m.rig, context.temp_allocator)
  mech.rig_drive(m.rig, values)
  for k in 1 ..= 3 do testing.expectf(t, abs(values[value_at(m, fmt.tprintf("arm_%d.bend", k))] - f32(k) / 3) < 1e-6, "copy %d of 3 is driven to %d/3", k - 1, k)
}

@(test)
test_a_clip_keys_the_rigs_bones_with_the_values_it_holds :: proc(t: ^testing.T) {
  model := two_armed({props = {{name = "lift"}}}, {drives = {{target = "arm.bend", expression = "2 * k", vars = {{name = "k", value = "torso.lift"}}}}})
  model.clips = {{
      name = "raise",
      fps = 1,
      fps_base = 1,
      range = {0, 1},
      curves = {{joint = "torso.lift", component = .VALUE, count = 2}, {joint = "r_arm.bend", component = .ROTATE_X, count = 2}},
      keys = {{frame = 0, interpolation = .LINEAR}, {frame = 1, value = 0.5, interpolation = .LINEAR}},
    }}
  m := build(model)
  defer body_destroy(&m)
  clip := m.rig.clips[0]
  testing.expect_value(t, clip.curves[0].bone, "torso.lift")
  testing.expect_value(t, clip.curves[1].bone, "r_arm.bend")
  testing.expect_value(t, clip.keys[1].value, 0.5)
}

@(test)
test_a_joint_is_bolted_its_gap_out_along_the_socket_with_its_hardware_on_both_bones :: proc(t: ^testing.T) {
  socket := geometry.Face{{1, 2, 3}, {1, 0, 0}, {0, 0, 1}}
  m := joint_rig({name = "elbow", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, size = 0.2}, socket, {})
  defer body_destroy(&m)
  gap := hardware_gap({kind = .HINGE, size = 0.2})
  testing.expect_value(t, len(m.rig.bones), 2)
  testing.expect_value(t, transmute(mech.Mat)m.rig.bones[0].rest, mech.IDENTITY)
  pivot := mech.mat_position(transmute(mech.Mat)m.rig.bones[1].rest)
  testing.expect(t, linalg.length(pivot - (socket.position + gap[0] * socket.normal)) < 1e-5)
  testing.expect(t, linalg.length(mech.mat_vector(transmute(mech.Mat)m.rig.bones[1].rest, {1, 0, 0}) - socket.forward) < 1e-5, "the hinge turns about the socket's forward")
  on := [2]int{}
  for n in m.rig.nodes do on[n.bone] += 1
  testing.expect(t, on[0] > 0 && on[1] > 0, "the female half on the holder, the male on the joint")
}

Warnings :: struct {
  texts: [dynamic]string,
}

collect :: proc(data: rawptr, _: log.Level, text: string, _: log.Options, _ := #caller_location) {
  append(&(^Warnings)(data).texts, strings.clone(text))
}

warnings_of :: proc(model: Model) -> []string {
  found := Warnings{make([dynamic]string)}
  logger := context.logger
  context.logger = {collect, &found, .Warning, {}}
  m := build(model)
  body_destroy(&m)
  context.logger = logger
  return found.texts[:]
}

release :: proc(texts: []string) {
  for text in texts do delete(text)
  delete(texts)
}

@(test)
test_a_joint_whose_stops_leave_almost_no_travel_is_reported_by_name :: proc(t: ^testing.T) {
  model := two_armed()
  model.parts[1].joints = slice.clone([]PartJoint{{name = "bend", kind = .HINGE, min = {-0.001, 0, 0}, max = {0.001, 0, 0}}}, context.temp_allocator)
  found := warnings_of(model)
  defer release(found)
  testing.expectf(t, len(found) == 2 && strings.contains(found[0], "l_arm.bend"), "each side's joint is named: %v", found)
  quiet := warnings_of(two_armed())
  defer release(quiet)
  testing.expect_value(t, len(quiet), 0)
}

@(test)
test_a_saved_design_loads_back_as_it_was :: proc(t: ^testing.T) {
  model := two_armed()
  model.pose = {{name = "l_arm.bend", values = {0.25}}}
  data, saved := model_save(model, context.temp_allocator)
  loaded, ok := model_load(data, context.temp_allocator)
  again, _ := model_save(loaded, context.temp_allocator)
  testing.expect(t, saved && ok && slice.equal(data, again), "saving what was loaded writes the same file")
}

@(test)
test_hardware_scales_with_its_size :: proc(t: ^testing.T) {
  one := hardware_gap({kind = .HINGE, size = 1})
  testing.expect_value(t, hardware_gap({kind = .HINGE, size = 2}), one * 2)
}

@(test)
test_a_balls_stud_grows_with_the_range_it_has_to_clear :: proc(t: ^testing.T) {
  narrow := hardware_gap({kind = .BALL, size = 1, min = {-0.1, 0, -0.1}, max = {0.1, 0, 0.1}})
  wide := hardware_gap({kind = .BALL, size = 1, min = {-1, 0, -1}, max = {1, 0, 1}})
  testing.expect(t, wide[1] > narrow[1], "a wider range needs a longer stud for the flange to clear the socket")
}

@(test)
test_a_dressed_joint_gets_its_hardware_and_gap_and_the_next_joint_bolts_onto_the_one_before :: proc(t: ^testing.T) {
  hinge := PartJoint{name = "a", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, size = 0.3}
  model := dress({parts = {{name = "p", joints = {hinge, {name = "b", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, size = 0.3}}}}})
  part := model.parts[0]
  testing.expect_value(t, part.joints[0].gap, hardware_gap({kind = .HINGE, size = 0.3}))
  rides := [3]int{}
  for s in part.shapes do rides[0 if s.ride == 1 else 1 if s.ride == 2 else 2] += 1
  testing.expect(t, rides[0] > 0 && rides[1] > 0, "the first joint's hardware rides its holder and its frame")
  testing.expect(t, rides[2] > 0, "the second joint's rides the first's frame and its own")
}
