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

// an arm: a shoulder turning about x, a forearm 1 below it turning about x, with a box on each; a control whose x turn
// drivers spread over both
@(private = "file")
Arm :: struct {
  rig:                          Rig,
  shoulder, elbow, control:     int,
  lift, bend, curl:             int,
}

@(private = "file")
arm :: proc() -> (a: Arm) {
  look := Piece{unit = .BOX, centre = {0, -0.5, 0}, size = {1, 1, 1}, free = {.ROTATE_X}}
  shoulder, elbow, control := look, look, Piece{free = {.ROTATE_X}}
  shoulder.name, shoulder.rest_at, shoulder.lo, shoulder.hi = "shoulder", {0, 2, 0}, {0 = -1}, {0 = 1}
  elbow.name, elbow.parent, elbow.rest_at, elbow.lo, elbow.hi = "elbow", 1, {0, -1, 0}, {0 = 0}, {0 = 2}
  control.name, control.parent = "arm.ctl", 0
  shoulder.parent = 0
  drivers := []Driver{
    {piece = "elbow", expression = "c * 2", vars = {{name = "c", piece = "arm.ctl"}}},
    {piece = "shoulder", expression = "c", vars = {{name = "c", piece = "arm.ctl"}}},
  }
  a.rig, _, _ = rig_make({{name = "root", parent = -1}, shoulder, elbow, control}, nil, drivers)
  a.shoulder, a.elbow, a.control = 1, 2, 3
  a.lift, a.bend, a.curl = slot_of(1, .ROTATE_X), slot_of(2, .ROTATE_X), slot_of(3, .ROTATE_X)
  return
}

@(private = "file")
posed :: proc(rig: Rig, values: []f32) -> (pieces, nodes: []Mat) {
  pieces = make([]Mat, len(rig.pieces), context.temp_allocator)
  nodes = make([]Mat, len(rig.nodes), context.temp_allocator)
  rig_drive(rig, values)
  pieces_world(rig, values, 1, pieces)
  nodes_world(rig, pieces, nodes)
  return
}

@(test)
test_a_piece_slides_then_turns_in_its_rest_and_its_nodes_follow :: proc(t: ^testing.T) {
  rig, _, _ := rig_make({{name = "b", parent = -1, rest_at = {1, 0, 0}, unit = .BOX, centre = {1, 0, 0}, size = {1, 1, 1}}})
  defer rig_destroy(&rig)
  pieces, nodes := posed(rig, {0, 0, math.PI / 2, 0, 2, 0})
  testing.expect(t, near(mat_position(pieces[0]), {1, 2, 0}), "the slide moves the piece along its own axis")
  testing.expect(t, near(mat_position(nodes[0]), {1, 3, 0}), "the turn swings the node about the slid pivot")
}

@(test)
test_a_pose_is_held_in_its_stops_and_an_axis_without_stops_is_free :: proc(t: ^testing.T) {
  rig, _, _ := rig_make({{name = "b", parent = -1, lo = {3 = -1}, hi = {3 = 1}}})
  defer rig_destroy(&rig)
  pieces, _ := posed(rig, {0, 0, 0, 5, 5, 0})
  testing.expect(t, near(mat_position(pieces[0]), {1, 5, 0}), "x stops at 1, y goes where it is put")
}

@(test)
test_an_axis_the_piece_is_not_free_on_still_moves_when_driven_or_posed :: proc(t: ^testing.T) {
  rig, _, ok := rig_make({{name = "b", parent = -1, free = {}}, {name = "c", parent = -1}}, nil, {{piece = "b", axis = .MOVE_X, expression = "3"}})
  defer rig_destroy(&rig)
  testing.expect(t, ok)
  values := rig_values(rig, context.temp_allocator)
  rig_drive(rig, values)
  pieces, _ := posed(rig, values)
  testing.expect(t, near(mat_position(pieces[0]), {3, 0, 0}), "free says what an artist poses, not what moves")
}

@(test)
test_drivers_run_once_what_they_read_is_set_whatever_order_they_were_added :: proc(t: ^testing.T) {
  piece := []Piece{{name = "b", parent = -1}}
  x := Var{"x", "b", .MOVE_X}
  rig, _, ok := rig_make(piece, nil, {{piece = "b", axis = .MOVE_Z, expression = "y + 1", vars = {{"y", "b", .MOVE_Y}}}, {piece = "b", axis = .MOVE_Y, expression = "x * 2", vars = {x}}})
  defer rig_destroy(&rig)
  values := make([]f32, len(rig.pieces) * AXES, context.temp_allocator)
  values[slot_of(0, .MOVE_X)] = 3
  rig_drive(rig, values)
  testing.expect(t, ok && values[slot_of(0, .MOVE_Z)] == 7, "z reads y after y reads x")
  round, _, round_ok := rig_make(piece, nil, {{piece = "b", axis = .MOVE_X, expression = "z", vars = {{"z", "b", .MOVE_Z}}}, {piece = "b", axis = .MOVE_Z, expression = "x", vars = {x}}})
  defer rig_destroy(&round)
  testing.expect(t, !round_ok, "drivers reading each other round do not compile")
  gone, _, missing := rig_make(piece, nil, {{piece = "b", axis = .MOVE_X, expression = "n", vars = {{"n", "nobody", .MOVE_X}}}})
  defer rig_destroy(&gone)
  testing.expect(t, !missing, "a driver reading no piece does not compile")
}

// the drivers of a file stay in the order they were authored: ordering them for their reads is the program's business
@(test)
test_compiling_leaves_the_authored_order_of_the_drivers :: proc(t: ^testing.T) {
  piece := []Piece{{name = "b", parent = -1}}
  drivers := []Driver{
    {piece = "b", axis = .MOVE_Z, expression = "y + 1", vars = {{"y", "b", .MOVE_Y}}},
    {piece = "b", axis = .MOVE_Y, expression = "x * 2", vars = {{"x", "b", .MOVE_X}}},
  }
  rig, _, _ := rig_make(piece, nil, drivers)
  defer rig_destroy(&rig)
  testing.expect_value(t, rig.drivers[0].axis, Axis.MOVE_Z)
  saved, _ := rig_save(rig, context.temp_allocator)
  again, _, _ := rig_load(saved, context.temp_allocator)
  testing.expect_value(t, again.drivers[0].axis, Axis.MOVE_Z)
}

@(test)
test_a_driver_reads_the_time_in_frames :: proc(t: ^testing.T) {
  rig, _, _ := rig_make({{name = "b", parent = -1}}, nil, {{piece = "b", axis = .ROTATE_Y, expression = "sin(frame / 10)"}})
  defer rig_destroy(&rig)
  values := make([]f32, AXES, context.temp_allocator)
  rig_drive(rig, values, 5)
  testing.expect(t, abs(values[slot_of(0, .ROTATE_Y)] - math.sin(f32(0.5))) < 1e-6, "frame is the clock the caller passes")
}

@(test)
test_code_overriding_a_control_moves_the_chain_its_drivers_spread_it_over :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  values := rig_values(a.rig, context.temp_allocator)
  rig_override(values, a.curl, 0.5, 1)
  rig_drive(a.rig, values)
  testing.expect(t, values[a.lift] == 0.5 && values[a.bend] == 1, "one number turns both joints")
  rig_override(values, a.curl, 2, 0)
  testing.expect_value(t, values[a.curl], 0.5)
}

@(private = "file")
ramp :: proc(piece: string, axis: Axis, from, to: f32) -> Clip {
  keys := make([]Key, 2, context.temp_allocator)
  keys[0] = {frame = 0, value = from, interpolation = .LINEAR}
  keys[1] = {frame = 10, value = to, interpolation = .LINEAR}
  curves := make([]Curve, 1, context.temp_allocator)
  curves[0] = {piece = piece, axis = axis, count = 2}
  return {name = piece, fps = 10, fps_base = 1, range = {0, 10}, curves = curves, keys = keys}
}

@(test)
test_a_piece_is_found_by_name_and_its_axis_by_slot :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  slot, ok := piece_slot(a.rig, "elbow", .ROTATE_X)
  testing.expect(t, ok && slot == a.bend)
  _, found := piece_slot(a.rig, "wrist", .ROTATE_X)
  testing.expect(t, !found)
}

@(test)
test_a_clip_binds_to_the_slot_of_the_piece_and_axis_it_names :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  bound := clip_bind(a.rig, ramp("elbow", .ROTATE_X, 0, 1), context.temp_allocator)
  missing := clip_bind(a.rig, ramp("wrist", .ROTATE_X, 0, 1), context.temp_allocator)
  testing.expect(t, int(bound[0]) == a.bend && missing[0] == -1, "elbow x is the bend; the rig has no wrist")
}

@(test)
test_a_mix_weighs_its_clips_and_eases_from_the_base_while_their_weights_fall_short :: proc(t: ^testing.T) {
  a := arm()
  defer rig_destroy(&a.rig)
  append(&a.rig.clips, ramp("shoulder", .ROTATE_X, 1, 1), ramp("shoulder", .ROTATE_X, 0, 0), ramp("elbow", .ROTATE_X, 0, 1))
  b0 := clip_bind(a.rig, a.rig.clips[0], context.temp_allocator)
  b1 := clip_bind(a.rig, a.rig.clips[1], context.temp_allocator)
  b2 := clip_bind(a.rig, a.rig.clips[2], context.temp_allocator)
  values := make([]f32, len(a.rig.pieces) * AXES, context.temp_allocator)
  mix(a.rig, {{clip = 0, bindings = b0, weight = 3}, {clip = 1, bindings = b1, weight = 1}}, values)
  testing.expect(t, abs(values[a.lift] - 0.75) < 1e-6, "the weighted mean of 1 and 0, 3 to 1")
  testing.expect(t, values[a.bend] == 0, "a slot no clip keys keeps its base")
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
  values := rig_values(loaded, context.temp_allocator)
  rig_override(values, a.curl, 0.5, 1)
  _, nodes := posed(loaded, values)
  want := rig_values(a.rig, context.temp_allocator)
  rig_override(want, a.curl, 0.5, 1)
  _, wanted := posed(a.rig, want)
  for n, i in nodes do testing.expect(t, near(mat_position(n), mat_position(wanted[i])), "every node lands where it did")
  testing.expect(t, loaded.clips[0].curves[0].piece == "elbow" && loaded.clips[0].curves[0].axis == .ROTATE_X, "its clips keep their targets")
  testing.expect(t, !strings.contains(string(data), `"nodes"`) && !strings.contains(string(data), `"ROTATE_X"`), "what rig_build makes and a field at zero are left out")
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

// a rig written as .mech or packed as .mechb reads back with every piece as it was
@(test)
test_a_rigs_pieces_survive_both_files :: proc(t: ^testing.T) {
  text := #load("../../examples/creative/hexapod/assets/quadrupod.mech", string)
  rig, _, ok := rig_load(transmute([]u8)text, context.temp_allocator)
  testing.expect(t, ok)
  json_data, _ := rig_save(rig, context.temp_allocator)
  again, _, again_ok := rig_load(json_data, context.temp_allocator)
  unpacked, _, unpacked_ok := rig_unpack(rig_pack(rig, context.temp_allocator), context.temp_allocator)
  testing.expect(t, again_ok && unpacked_ok)
  for other in ([]Rig{again, unpacked}) {
    testing.expect_value(t, len(other.pieces), len(rig.pieces))
    testing.expect_value(t, len(other.nodes), len(rig.nodes))
    for p, i in rig.pieces do testing.expect(t, p == other.pieces[i])
  }
}
