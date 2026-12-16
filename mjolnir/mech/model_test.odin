#+build !js
package mech

import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"

@(private = "file")
TORSO := Part {
  name   = "torso",
  slots  = {{name = "shoulder", position = {1, 0, 0}, normal = {1, 0, 0}, forward = {0, 0, 1}, mirror = .X}},
  shapes = {{unit = .BOX, size = {1.6, 1, 1}}},
}

@(private = "file")
ARM := Part {
  name   = "arm",
  joints = {{name = "bend", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}}},
  shapes = {{unit = .BOX, position = {0, -0.5, 0}, size = {0.4, 1, 0.4}}},
}

@(private = "file")
two_armed :: proc(bend: PartJoint = {}) -> Model {
  arm := ARM
  arm.joints = slice.clone([]PartJoint{{name = "bend", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, size = bend.size}}, context.temp_allocator)
  return Model {
    parts = slice.clone([]Part{TORSO, arm}, context.temp_allocator),
    assembly = slice.clone([]Instance{{name = "torso", part = "torso"}, {name = "arm", part = "arm", parent = "torso", slot = "shoulder"}}, context.temp_allocator),
  }
}

@(test)
test_a_slot_that_mirrors_grows_a_part_on_each_side_and_names_its_joints_by_side :: proc(t: ^testing.T) {
  body := model_build(two_armed())
  defer body_destroy(&body)
  _, left := channel_find(body, "l_arm.bend")
  _, right := channel_find(body, "r_arm.bend")
  testing.expect(t, left && right, "an arm on each side, its joint named side_part.joint")
  testing.expect(t, slice.contains(body.frame_names[:], "l_arm.bend"), "a single-frame joint's frame is named as its channel")
}

@(test)
test_a_joint_with_several_frames_names_each_by_its_place_in_the_joint :: proc(t: ^testing.T) {
  model := two_armed()
  model.parts[1].joints = slice.clone([]PartJoint{{name = "shoulder", kind = .CARDAN, min = {-1, 0, -1}, max = {1, 0, 1}}}, context.temp_allocator)
  body := model_build(model)
  defer body_destroy(&body)
  testing.expect(t, slice.contains(body.frame_names[:], "l_arm.shoulder#0"), "the first frame")
  testing.expect(t, slice.contains(body.frame_names[:], "l_arm.shoulder#1"), "the second frame")
}

@(test)
test_a_stance_adds_its_values_to_the_channels_it_names :: proc(t: ^testing.T) {
  body := model_build(two_armed())
  defer body_destroy(&body)
  channel, _ := channel_find(body, "r_arm.bend")
  values := stance_values(body, {{name = "r_arm.bend", values = {0.5}}, {name = "nothing.here", values = {1}}})
  testing.expect_value(t, values[channel.first], 0.5)
  testing.expect_value(t, math.sum(values), 0.5)
}

@(test)
test_a_joint_size_scales_the_hardware_it_is_built_with :: proc(t: ^testing.T) {
  bulk :: proc(body: Body) -> (total: f32) {
    for p in body.rig.pieces do total += abs(linalg.determinant(p.local))
    return
  }
  fitted := model_build(two_armed({size = 1}))
  defer body_destroy(&fitted)
  grown := model_build(two_armed({size = 2}))
  defer body_destroy(&grown)
  testing.expect_value(t, len(grown.rig.pieces), len(fitted.rig.pieces))
  testing.expect(t, bulk(grown) > bulk(fitted), "the same pieces, bigger")
}

@(test)
test_a_saved_model_loads_back_as_it_was :: proc(t: ^testing.T) {
  model := two_armed()
  model.pose = {{name = "l_arm.bend", values = {0.25}}}
  model.clips = {{name = "wave", fps = 24, fps_base = 1, range = {1, 25}, curves = {{joint = "l_arm.bend", component = .ROTATE_X, count = 1}}, keys = {{frame = 1, value = 0.5, interpolation = .SINE, easing = .IN_OUT}}}}
  data, saved := model_save(model, context.temp_allocator)
  testing.expect(t, saved)
  loaded, ok := model_load(data, context.temp_allocator)
  testing.expect(t, ok)
  again, _ := model_save(loaded, context.temp_allocator)
  testing.expect(t, slice.equal(data, again), "saving what was loaded writes the same file")
  testing.expect_value(t, loaded.clips[0].keys[0].easing, Easing.IN_OUT)
}

@(test)
test_a_clip_moves_only_the_values_it_has_curves_for :: proc(t: ^testing.T) {
  body := model_build(two_armed())
  defer body_destroy(&body)
  clip := Clip {
    name = "wave",
    fps = 24,
    fps_base = 1,
    range = {0, 24},
    curves = {
      {joint = "l_arm.bend", component = .ROTATE_X, count = 2},
      {joint = "no.such", component = .ROTATE_X, count = 2},
      {joint = "r_arm.bend", component = .ROTATE_Y, count = 2},
    },
    keys = {{frame = 0, value = 0, interpolation = .LINEAR}, {frame = 24, value = 1, interpolation = .LINEAR}},
  }
  clip.curves[1].first, clip.curves[2].first = 0, 0
  bindings := clip_bind(body, clip, context.temp_allocator)
  values := make([]f32, body.rig.values, context.temp_allocator)
  slice.fill(values, 9)
  clip_sample(clip, bindings, 0.5, values)
  left, _ := channel_find(body, "l_arm.bend")
  testing.expect_value(t, values[left.first], 0.5)
  testing.expect_value(t, slice.count(values, 9), len(values) - 1)
}

@(test)
test_a_looping_clip_repeats_over_its_range_and_a_held_one_stays_on_its_last_frame :: proc(t: ^testing.T) {
  body := model_build(two_armed())
  defer body_destroy(&body)
  clip := Clip {
    fps = 24,
    fps_base = 1,
    range = {0, 24},
    curves = {{joint = "l_arm.bend", component = .ROTATE_X, count = 2}},
    keys = {{frame = 0, value = 0, interpolation = .LINEAR}, {frame = 24, value = 1, interpolation = .LINEAR}},
  }
  bindings := clip_bind(body, clip, context.temp_allocator)
  values := make([]f32, body.rig.values, context.temp_allocator)
  at, _ := channel_find(body, "l_arm.bend")
  clip_sample(clip, bindings, 1.5, values)
  testing.expect_value(t, values[at.first], 0.5)
  clip_sample(clip, bindings, 1.5, values, loop = false)
  testing.expect_value(t, values[at.first], 1)
}

@(test)
test_a_flipped_joint_turns_the_other_way_for_a_positive_value :: proc(t: ^testing.T) {
  model := two_armed()
  model.parts[1].joints = slice.clone([]PartJoint{{name = "bend", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, flip = {true, false, false}}}, context.temp_allocator)
  flipped := model_build(model)
  defer body_destroy(&flipped)
  plain := model_build(two_armed())
  defer body_destroy(&plain)
  at := proc(body: Body) -> f32 {
    f, _ := frame_index(body, "l_arm.bend")
    return body.rig.frames[f].turn[0]
  }
  testing.expect_value(t, at(plain), 1)
  testing.expect_value(t, at(flipped), -1)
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
  body := model_build(model)
  defer body_destroy(&body)
  world := make([]Mat, len(body.rig.pieces), context.temp_allocator)
  pieces_world(body.rig, body_rest(body, make([]f32, body.rig.values, context.temp_allocator)), world)
  centre :: proc(body: Body, world: []Mat, name: string) -> [3]f32 {
    for s in body.shapes do if s.name == name do return mat_point(world[s.first], {})
    return {}
  }
  left, right := centre(body, world, "l_hand"), centre(body, world, "r_hand")
  testing.expect(t, linalg.length(left - {-right.x, right.y, right.z}) < 1e-4, "the right hand sits where the left one reflects across the torso's plane")
  testing.expect(t, abs(left.z) > 0.1, "the hand is off the torso's plane along an axis the reflection leaves alone")
}

@(test)
test_the_shapes_of_a_part_are_listed_apart_from_its_joint_hardware :: proc(t: ^testing.T) {
  body := model_build(two_armed())
  defer body_destroy(&body)
  for s in body.shapes {
    if s.name != "l_arm" do continue
    testing.expect(t, s.first > 0, "the hardware is made before the shapes")
    testing.expect_value(t, s.count, 1)
    testing.expect_value(t, s.first + s.count, len(body.rig.pieces) / 2 + 1)
  }
}
