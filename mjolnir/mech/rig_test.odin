#+build !js
package mech

import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"

@(private = "file")
near :: proc(a, b: [3]f32) -> bool {
  return linalg.length(a - b) < 1e-4
}

@(private = "file")
place :: proc(position: [3]f32) -> Mat {
  return linalg.matrix4_translate_f32(position)
}

// an arm: a shoulder turning about x, a forearm 1 below it turning about x, with a box on each; a control bone whose x
// turn drivers spread over both
@(private = "file")
Arm :: struct {
  rig:                                 Rig,
  shoulder, elbow, control, bend, lift: int,
}

@(private = "file")
arm :: proc() -> (a: Arm) {
  root := rig_bone(&a.rig, "root", -1)
  a.shoulder = rig_bone(&a.rig, "shoulder", root, place({0, 2, 0}))
  a.elbow = rig_bone(&a.rig, "elbow", a.shoulder, place({0, -1, 0}))
  a.control = rig_bone(&a.rig, "arm.ctl", root)
  rig_node(&a.rig, a.shoulder, .BOX, place({0, -0.5, 0}))
  rig_node(&a.rig, a.elbow, .BOX, place({0, -0.5, 0}))
  a.lift = rig_channel(&a.rig, a.shoulder, .ROTATE_X, -1, 1)
  a.bend = rig_channel(&a.rig, a.elbow, .ROTATE_X, 0, 2)
  curl := rig_channel(&a.rig, a.control, .ROTATE_X)
  rig_driver(&a.rig, a.bend, "c * 2", {{"c", i32(curl)}})
  rig_driver(&a.rig, a.lift, "c", {{"c", i32(curl)}})
  rig_compile(&a.rig)
  return
}

@(private = "file")
posed :: proc(rig: Rig, values: []f32) -> (bones, nodes: []Mat) {
  bones = make([]Mat, len(rig.bones), context.temp_allocator)
  nodes = make([]Mat, len(rig.nodes), context.temp_allocator)
  rig_drive(rig, values)
  bones_world(rig, values, 1, bones)
  nodes_world(rig, bones, nodes)
  return
}

@(test)
test_a_bone_slides_then_turns_in_its_rest_and_its_nodes_follow :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  b := rig_bone(&rig, "b", -1, place({1, 0, 0}))
  rig_channel(&rig, b, .MOVE_Y)
  rig_channel(&rig, b, .ROTATE_Z)
  rig_node(&rig, b, .BOX, place({1, 0, 0}))
  bones, nodes := posed(rig, {2, math.PI / 2})
  testing.expect(t, near(mat_position(bones[b]), {1, 2, 0}), "the slide moves the bone along its own axis")
  testing.expect(t, near(mat_position(nodes[0]), {1, 3, 0}), "the turn swings the node about the slid pivot")
}

@(test)
test_a_value_is_held_in_its_stops_and_a_channel_without_stops_is_free :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  b := rig_bone(&rig, "b", -1)
  rig_channel(&rig, b, .MOVE_X, -1, 1)
  rig_channel(&rig, b, .MOVE_Y)
  bones, _ := posed(rig, {5, 5})
  testing.expect(t, near(mat_position(bones[b]), {1, 5, 0}), "x stops at 1, y goes where it is put")
}

@(test)
test_drivers_run_once_what_they_read_is_set_whatever_order_they_were_added :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  b := rig_bone(&rig, "b", -1)
  x := rig_channel(&rig, b, .MOVE_X)
  y := rig_channel(&rig, b, .MOVE_Y)
  z := rig_channel(&rig, b, .MOVE_Z)
  rig_driver(&rig, z, "y + 1", {{"y", i32(y)}})
  rig_driver(&rig, y, "x * 2", {{"x", i32(x)}})
  _, ok := rig_compile(&rig)
  values := []f32{3, 0, 0}
  rig_drive(rig, values)
  testing.expect(t, ok && values[2] == 7, "z reads y after y reads x")
  rig_driver(&rig, x, "z", {{"z", i32(z)}})
  _, ok = rig_compile(&rig)
  testing.expect(t, !ok, "drivers reading each other round do not compile")
}

@(test)
test_a_driver_reads_the_time_in_frames :: proc(t: ^testing.T) {
  rig: Rig
  defer rig_destroy(&rig)
  b := rig_bone(&rig, "b", -1)
  rig_driver(&rig, rig_channel(&rig, b, .ROTATE_Y), "sin(frame / 10)", {})
  rig_compile(&rig)
  values := []f32{0}
  rig_drive(rig, values, 5)
  testing.expect(t, abs(values[0] - math.sin(f32(0.5))) < 1e-6, "frame is the clock the caller passes")
}

@(test)
test_code_overriding_a_control_moves_the_chain_its_drivers_spread_it_over :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  values := rig_values(a.rig, context.temp_allocator)
  control, _ := channel_find(a.rig, a.control, .ROTATE_X)
  rig_override(values, control, 0.5, 1)
  rig_drive(a.rig, values)
  testing.expect(t, values[a.lift] == 0.5 && values[a.bend] == 1, "one number turns both joints")
  rig_override(values, control, 2, 0)
  testing.expect_value(t, values[control], 0.5)
}

@(private = "file")
ramp :: proc(bone: string, axis: Axis, from, to: f32) -> Clip {
  keys := make([]Key, 2, context.temp_allocator)
  keys[0] = {frame = 0, value = from, interpolation = .LINEAR}
  keys[1] = {frame = 10, value = to, interpolation = .LINEAR}
  curves := make([]Curve, 1, context.temp_allocator)
  curves[0] = {bone = bone, axis = axis, count = 2}
  return {name = bone, fps = 10, fps_base = 1, range = {0, 10}, curves = curves, keys = keys}
}

@(test)
test_a_clip_binds_to_the_channel_of_the_bone_and_axis_it_names :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  bound := clip_bind(a.rig, ramp("elbow", .ROTATE_X, 0, 1), context.temp_allocator)
  missing := clip_bind(a.rig, ramp("elbow", .ROTATE_Y, 0, 1), context.temp_allocator)
  testing.expect(t, int(bound[0]) == a.bend && missing[0] == -1, "elbow x is the bend; the elbow has no y")
}

@(test)
test_a_mix_weighs_its_clips_and_eases_from_the_base_while_their_weights_fall_short :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  append(&a.rig.clips, ramp("shoulder", .ROTATE_X, 1, 1), ramp("shoulder", .ROTATE_X, 0, 0), ramp("elbow", .ROTATE_X, 0, 1))
  b0 := clip_bind(a.rig, a.rig.clips[0], context.temp_allocator)
  b1 := clip_bind(a.rig, a.rig.clips[1], context.temp_allocator)
  b2 := clip_bind(a.rig, a.rig.clips[2], context.temp_allocator)
  values := make([]f32, len(a.rig.channels), context.temp_allocator)
  mix(a.rig, {{clip = 0, bindings = b0, weight = 3}, {clip = 1, bindings = b1, weight = 1}}, values)
  testing.expect(t, abs(values[a.lift] - 0.75) < 1e-6, "the weighted mean of 1 and 0, 3 to 1")
  testing.expect(t, values[a.bend] == 0, "a channel no clip keys keeps its base")
  mix(a.rig, {{clip = 0, bindings = b0, weight = 0.25}}, values)
  testing.expect(t, abs(values[a.lift] - 0.25) < 1e-6, "a quarter weight is a quarter of the way from the base")
  mix(a.rig, {{clip = 0, bindings = b0, weight = 1}, {clip = 2, bindings = b2, seconds = 0.5, weight = 0.5, additive = true}}, values)
  testing.expect(t, values[a.lift] == 1 && abs(values[a.bend] - 0.25) < 1e-6, "an additive clip adds half its motion so far")
}

@(test)
test_a_looping_cycle_travels_its_rise_every_loop_it_plays :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  clip := ramp("shoulder", .ROTATE_X, 0, 2)
  bound := clip_bind(a.rig, clip, context.temp_allocator)
  testing.expect(t, abs(clip_travel(clip, bound, a.lift, 0.5, 2.5) - 4) < 1e-4, "two loops of 2")
  testing.expect(t, abs(clip_travel(clip, bound, a.lift, 0.25, 0.5, loop = false) - 0.5) < 1e-4, "within one loop, what it moved")
  testing.expect(t, abs(clip_length(clip) - 1) < 1e-6, "10 frames at 10 a second")
}

@(test)
test_a_saved_rig_loads_back_as_it_was :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  append(&a.rig.clips, ramp("elbow", .ROTATE_X, 0, 1))
  data, saved := rig_save(a.rig, context.temp_allocator)
  loaded, _, ok := rig_load(data, context.temp_allocator)
  testing.expect(t, saved && ok, "it saves and loads")
  control, _ := channel_find(loaded, a.control, .ROTATE_X)
  values := rig_values(loaded, context.temp_allocator)
  rig_override(values, control, 0.5, 1)
  _, nodes := posed(loaded, values)
  want := rig_values(a.rig, context.temp_allocator)
  rig_override(want, control, 0.5, 1)
  _, wanted := posed(a.rig, want)
  for n, i in nodes do testing.expect(t, near(mat_position(n), mat_position(wanted[i])), "every node lands where it did")
  testing.expect(t, loaded.clips[0].curves[0].bone == "elbow" && loaded.clips[0].curves[0].axis == .ROTATE_X, "its clips keep their targets")
  testing.expect(t, !strings.contains(string(data), `"glow"`) && !strings.contains(string(data), `"ROTATE_X"`), "a field at zero is left out")
}

@(test)
test_a_packed_rig_loads_back_as_it_was :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  append(&a.rig.clips, ramp("elbow", .ROTATE_X, 0, 1))
  packed := rig_pack(a.rig, context.temp_allocator)
  json, _ := rig_save(a.rig, context.temp_allocator)
  loaded, _, ok := rig_load(packed, context.temp_allocator)
  testing.expect(t, ok, "rig_load reads it")
  again, _ := rig_save(loaded, context.temp_allocator)
  testing.expect(t, string(again) == string(json), "every field is as it was")
  testing.expect(t, len(packed) < len(json), "it is smaller than the .mech")
  _, _, truncated := rig_load(packed[:len(packed) - 1], context.temp_allocator)
  testing.expect(t, !truncated, "a file cut short is refused")
}
