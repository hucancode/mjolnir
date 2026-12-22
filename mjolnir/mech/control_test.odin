#+build !js
#+private
package mech

import "core:math"
import "core:math/linalg"
import "core:testing"

pose_of :: proc(rig: Rig, root := IDENTITY) -> (values: []f32, world: []Mat) {
  values = rig_values(rig, context.temp_allocator)
  world = make([]Mat, len(rig.pieces), context.temp_allocator)
  rig_solve(rig, values, root)
  pieces_world(rig, values, root, world)
  return
}

// a bone along y, hung from its parent at the parent's tip, free to turn about every axis
bone :: proc(name: string, parent: i32, at: [3]f32 = {0, 1, 0}) -> Piece {
  return {name = name, parent = parent, rest_at = at, free = {.ROTATE_X, .ROTATE_Y, .ROTATE_Z}}
}

@(test)
test_euler_angles_undo_every_order :: proc(t: ^testing.T) {
  turns := [3]f32{0.4, -0.7, 1.1}
  for order in Euler {
    got := euler_angles(euler_matrix(turns, order), order)
    testing.expectf(t, linalg.length(got - turns) < 1e-4, "%v: %v", order, got)
  }
}

@(test)
test_copy_rotation_faces_as_the_target_does :: proc(t: ^testing.T) {
  target := bone("target", -1, {3, 0, 0})
  target.pose = {0.5, 0.3, -0.4, 0, 0, 0}
  rig, _, ok := rig_make({target, bone("follower", -1)}, controls = {{kind = .COPY_ROTATION, piece = "follower", target = "target"}}, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  testing.expect(t, linalg.length(mat_vector(world[1], {0, 1, 0}) - mat_vector(world[0], {0, 1, 0})) < 1e-4)
  testing.expect(t, linalg.length(mat_vector(world[1], {1, 0, 0}) - mat_vector(world[0], {1, 0, 0})) < 1e-4)
}

@(test)
test_damped_track_points_the_bone_at_the_target :: proc(t: ^testing.T) {
  target := Piece{name = "target", parent = -1, rest_at = {2, 3, 1}}
  rig, _, ok := rig_make({target, bone("arm", -1, {0, 0, 0})}, controls = {{kind = .DAMPED_TRACK, piece = "arm", target = "target"}}, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  want := linalg.normalize([3]f32{2, 3, 1})
  testing.expect(t, linalg.length(mat_vector(world[1], {0, 1, 0}) - want) < 1e-4)
}

@(test)
test_limit_distance_holds_a_piece_within_reach_of_its_target :: proc(t: ^testing.T) {
  slider := Piece{name = "slider", parent = -1, rest_at = {5, 0, 0}, free = {.MOVE_X, .MOVE_Y, .MOVE_Z}}
  controls := []Control{{kind = .LIMIT_DISTANCE, piece = "slider", target = "anchor", distance = 2}}
  rig, _, ok := rig_make({{name = "anchor", parent = -1, rest_at = {1, 0, 0}}, slider}, controls = controls, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  testing.expect_value(t, linalg.distance(mat_position(world[1]), mat_position(world[0])), 2)
  slider.rest_at = {1.5, 0, 0}
  rig, _, _ = rig_make({{name = "anchor", parent = -1, rest_at = {1, 0, 0}}, slider}, controls = controls, allocator = context.temp_allocator)
  _, world = pose_of(rig)
  testing.expect_value(t, mat_position(world[1]).x, 1.5)
}

@(test)
test_ik_reaches_the_target_with_a_two_bone_arm :: proc(t: ^testing.T) {
  upper, lower := bone("upper", -1), bone("lower", 0)
  upper.free, lower.free = {.ROTATE_Z}, {.ROTATE_Z}
  lower.pose = {2 = 0.3}
  hand := Piece{name = "hand", parent = 1, rest_at = {0, 1, 0}}
  goal := Piece{name = "goal", parent = -1, rest_at = {1.2, 1.1, 0}}
  rig, _, ok := rig_make({upper, lower, hand, goal}, controls = {{kind = .IK, piece = "lower", target = "goal", chain = 2, tip = {0, 1, 0}}}, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  tip := mat_point(world[1], {0, 1, 0})
  testing.expectf(t, linalg.distance(tip, mat_position(world[3])) < 0.02, "tip %v", tip)
}

@(test)
test_ik_turns_a_two_axis_joint_in_the_order_the_piece_turns :: proc(t: ^testing.T) {
  for order in Euler {
    shoulder, elbow := bone("shoulder", -1), bone("elbow", 0)
    shoulder.free, shoulder.order = {.ROTATE_X, .ROTATE_Y}, order
    elbow.free = {.ROTATE_X}
    reached := shoulder
    reached.pose, elbow.pose = {0.6, -0.5, 0, 0, 0, 0}, {0.9, 0, 0, 0, 0, 0}
    posed, _, _ := rig_make({reached, elbow}, allocator = context.temp_allocator)
    _, held := pose_of(posed)
    elbow.pose = {}
    goal := Piece{name = "goal", parent = -1, rest_at = mat_point(held[1], {0, 1, 0})}
    rig, _, ok := rig_make({shoulder, elbow, goal}, controls = {{kind = .IK, piece = "elbow", target = "goal", chain = 2, tip = {0, 1, 0}}}, allocator = context.temp_allocator)
    testing.expect(t, ok)
    values, world := pose_of(rig)
    tip := mat_point(world[1], {0, 1, 0})
    testing.expectf(t, linalg.distance(tip, mat_position(world[2])) < 0.01, "%v: tip %v", order, tip)
    testing.expectf(t, abs(values[slot_of(0, .ROTATE_Z)]) < 1e-5, "%v: turned about an axis it does not turn about", order)
  }
}

@(test)
test_ik_leaves_a_stiff_axis_to_the_joints_around_it :: proc(t: ^testing.T) {
  turns :: proc(stiff: f32) -> (values: []f32, reached: f32) {
    a, b, c := bone("a", -1), bone("b", 0), bone("c", 1)
    for p in ([]^Piece{&a, &b, &c}) do p.free = {.ROTATE_Z}
    b.stiff = {2 = stiff}
    goal := Piece{name = "goal", parent = -1, rest_at = {-1.4, 1.8, 0}}
    rig, _, _ := rig_make({a, b, c, goal}, controls = {{kind = .IK, piece = "c", target = "goal", chain = 3, tip = {0, 1, 0}}}, allocator = context.temp_allocator)
    v, world := pose_of(rig)
    return v, linalg.distance(mat_point(world[2], {0, 1, 0}), mat_position(world[3]))
  }
  loose, loose_gap := turns(0)
  firm, firm_gap := turns(0.9)
  testing.expectf(t, abs(firm[slot_of(1, .ROTATE_Z)]) < abs(loose[slot_of(1, .ROTATE_Z)]) * 0.5, "%v against %v", firm[slot_of(1, .ROTATE_Z)], loose[slot_of(1, .ROTATE_Z)])
  testing.expectf(t, loose_gap < 0.02 && firm_gap < 0.02, "both reach: %v, %v", loose_gap, firm_gap)
}

@(test)
test_ik_bends_a_limb_toward_its_pole_and_still_reaches :: proc(t: ^testing.T) {
  for side in ([2]f32{1, -1}) {
    upper, lower := bone("upper", -1), bone("lower", 0)
    upper.free, lower.free = {.ROTATE_X, .ROTATE_Z}, {.ROTATE_X}
    lower.lo, lower.hi = {-2.5, 0, 0, 0, 0, 0}, {2.5, 0, 0, 0, 0, 0}
    lower.pose = {-0.2 * side, 0, 0, 0, 0, 0}
    goal := Piece{name = "goal", parent = -1, rest_at = {0, 1.0, 1.4}}
    pole := Piece{name = "pole", parent = -1, rest_at = {0, 1, 2 * side}}
    controls := []Control{{kind = .IK, piece = "lower", target = "goal", pole = "pole", chain = 2, tip = {0, 1, 0}}}
    rig, _, ok := rig_make({upper, lower, goal, pole}, controls = controls, allocator = context.temp_allocator)
    testing.expect(t, ok)
    _, world := pose_of(rig)
    tip := mat_point(world[1], {0, 1, 0})
    testing.expectf(t, linalg.distance(tip, mat_position(world[2])) < 0.02, "side %v: tip %v", side, tip)
    line := linalg.normalize(goal.rest_at)
    across :: proc(v, line: [3]f32) -> [3]f32 {return v - line * linalg.dot(v, line)}
    testing.expectf(t, linalg.dot(across(mat_position(world[1]), line), across(pole.rest_at, line)) > 0, "side %v: the elbow at %v", side, mat_position(world[1]))
  }
}

@(test)
test_a_piece_a_control_steers_gets_no_joint_hardware :: proc(t: ^testing.T) {
  frame := Piece{name = "frame", parent = -1, unit = .BOX, size = {1, 1, 1}}
  arm := Piece{name = "arm", parent = 0, rest_at = {0, 1, 0}, free = {.ROTATE_X}, unit = .BOX, centre = {0, 0.5, 0}, size = {0.2, 1, 0.2}}
  nodes :: proc(goal: Piece, frame, arm: Piece) -> int {
    rig, _, ok := rig_make({frame, arm, goal}, controls = {{kind = .IK, piece = "arm", target = "goal", chain = 1}}, allocator = context.temp_allocator)
    assert(ok)
    return len(rig.nodes)
  }
  held := Piece{name = "goal", parent = 0, rest_at = {2, 0, 0}, unit = .BOX, size = {0.3, 0.3, 0.3}}
  moving := held
  moving.free = {.MOVE_X, .MOVE_Y, .MOVE_Z}
  testing.expect_value(t, nodes(moving, frame, arm), nodes(held, frame, arm))
  bare := moving
  bare.size = 0
  testing.expect_value(t, nodes(bare, frame, arm), nodes(Piece{name = "goal", parent = 0, rest_at = {2, 0, 0}}, frame, arm))
}

@(test)
test_ik_keeps_a_hinge_within_its_stops :: proc(t: ^testing.T) {
  upper, lower := bone("upper", -1), bone("lower", 0)
  upper.free, lower.free = {.ROTATE_Z}, {.ROTATE_Z}
  lower.lo, lower.hi = {2 = 0}, {2 = 2}
  goal := Piece{name = "goal", parent = -1, rest_at = {0, 0.2, 0}}
  rig, _, _ := rig_make({upper, lower, goal}, controls = {{kind = .IK, piece = "lower", target = "goal", chain = 2, tip = {0, 1, 0}}}, allocator = context.temp_allocator)
  values, _ := pose_of(rig)
  testing.expectf(t, values[slot_of(1, .ROTATE_Z)] >= -1e-4, "the knee bent backward: %v", values[slot_of(1, .ROTATE_Z)])
}

@(test)
test_spline_ik_lays_a_chain_along_its_curve :: proc(t: ^testing.T) {
  links: [dynamic]Piece
  handles := [][3]f32{{0, 0, 0}, {0, 1.2, 0}, {0.8, 2.2, 0}, {2, 2.8, 0}}
  names := []string{"h0", "h1", "h2", "h3"}
  for h, k in handles do append(&links, Piece{name = names[k], parent = -1, rest_at = h})
  append(&links, bone("s0", -1, {0, 0, 0}), bone("s1", 4), bone("s2", 5), bone("s3", 6), Piece{name = "end", parent = 7, rest_at = {0, 1, 0}})
  rig, _, ok := rig_make(links[:], controls = {{kind = .SPLINE_IK, piece = "s3", handles = names, chain = 4, tip = {0, 1, 0}}}, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  turned := mat_vector(world[7], {0, 1, 0})
  testing.expectf(t, turned.x > 0.3, "the last link follows the curve to the right: %v", turned)
  testing.expectf(t, mat_position(world[8]).x > 0.8, "the chain's end reaches out along the curve: %v", mat_position(world[8]))
}

@(test)
test_a_weighted_control_applies_that_share_of_itself :: proc(t: ^testing.T) {
  target := Piece{name = "target", parent = -1, rest_at = {0, 3, 0}}
  whole, half := Control{kind = .DAMPED_TRACK, piece = "arm", target = "target"}, Control{kind = .DAMPED_TRACK, piece = "arm", target = "target", weight = 0.5}
  arm := bone("arm", -1, {0, 0, 0})
  arm.pose = {2 = 0}
  target.rest_at = {3, 0, 0}
  a, _, _ := rig_make({target, arm}, controls = {whole}, allocator = context.temp_allocator)
  b, _, _ := rig_make({target, arm}, controls = {half}, allocator = context.temp_allocator)
  full, _ := pose_of(a)
  part, _ := pose_of(b)
  testing.expect(t, abs(full[slot_of(1, .ROTATE_Z)] - -math.PI / 2) < 1e-4)
  testing.expect(t, abs(part[slot_of(1, .ROTATE_Z)] - -math.PI / 4) < 1e-4)
}

@(test)
test_controls_survive_a_file_and_the_binary_form :: proc(t: ^testing.T) {
  control := Control{kind = .IK, piece = "lower", target = "goal", pole = "goal", chain = 2, tip = {0, 1, 0}, weight = 0.5}
  rig, _, _ := rig_make({bone("upper", -1), bone("lower", 0), {name = "goal", parent = -1}}, controls = {control}, allocator = context.temp_allocator)
  text, _ := rig_save(rig, context.temp_allocator)
  loaded, _, ok := rig_load(text, context.temp_allocator)
  testing.expect(t, ok)
  testing.expect_value(t, loaded.controls[0].kind, ControlKind.IK)
  testing.expect_value(t, loaded.controls[0].tip, [3]f32{0, 1, 0})
  testing.expect_value(t, loaded.controls[0].bound.chain[0], 0)
  packed, _, ok2 := rig_unpack(rig_pack(rig, context.temp_allocator), context.temp_allocator)
  testing.expect(t, ok2)
  testing.expect_value(t, packed.controls[0].weight, 0.5)
}

@(test)
test_a_control_of_no_piece_is_refused :: proc(t: ^testing.T) {
  _, error, ok := rig_make({bone("a", -1)}, controls = {{kind = .COPY_ROTATION, piece = "a", target = "nobody"}}, allocator = context.temp_allocator)
  testing.expect(t, !ok && error != "")
}

@(test)
test_a_detached_piece_follows_its_holder_but_keeps_its_level :: proc(t: ^testing.T) {
  holder := bone("holder", -1, {0, 0, 0})
  holder.pose = {0, 0, 1.2, 0, 0, 0}
  head := Piece{name = "head", parent = 0, rest_at = {0, 1, 0}, detached = true}
  rig, _, ok := rig_make({holder, head}, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  want := mat_point(world[0], {0, 1, 0})
  testing.expectf(t, linalg.length(mat_position(world[1]) - want) < 1e-5, "the head hangs from the holder's tip: %v", mat_position(world[1]))
  testing.expectf(t, linalg.length(mat_vector(world[1], {0, 1, 0}) - {0, 1, 0}) < 1e-5, "the head stays upright as the holder turns")
}

@(test)
test_a_detached_piece_turns_as_the_root_does :: proc(t: ^testing.T) {
  head := Piece{name = "head", parent = -1, rest_at = {0, 1, 0}, detached = true}
  rig, _, _ := rig_make({head}, allocator = context.temp_allocator)
  values := rig_values(rig, context.temp_allocator)
  world := make([]Mat, 1, context.temp_allocator)
  root := linalg.matrix4_rotate_f32(math.PI / 2, [3]f32{0, 0, 1})
  pieces_world(rig, values, root, world)
  testing.expectf(t, linalg.length(mat_vector(world[0], {0, 1, 0}) - mat_vector(root, {0, 1, 0})) < 1e-5, "%v", world[0])
}

@(test)
test_an_ik_chain_may_hang_from_a_detached_piece :: proc(t: ^testing.T) {
  holder := bone("holder", -1, {0, 0, 0})
  holder.pose = {0, 0, 0.8, 0, 0, 0}
  upper := bone("upper", 0, {0, 1, 0})
  upper.detached = true
  lower := bone("lower", 1)
  tip := Piece{name = "tip", parent = 2, rest_at = {0, 1, 0}}
  goal := Piece{name = "goal", parent = -1, rest_at = {0.5, 1.2, 0.8}}
  rig, _, ok := rig_make({holder, upper, lower, tip, goal}, controls = {{kind = .IK, piece = "lower", target = "goal", chain = 2, tip = {0, 1, 0}}}, allocator = context.temp_allocator)
  testing.expect(t, ok)
  _, world := pose_of(rig)
  reached := linalg.length(mat_position(world[3]) - mat_position(world[4]))
  testing.expectf(t, reached < 1e-2, "the chain reaches its goal from a level hip: %v", reached)
}

@(test)
test_a_chain_may_not_have_a_detached_piece_below_its_top :: proc(t: ^testing.T) {
  upper := bone("upper", -1, {0, 0, 0})
  lower := bone("lower", 0)
  lower.detached = true
  _, _, ok := rig_make({upper, lower, {name = "goal", parent = -1}}, controls = {{kind = .IK, piece = "lower", target = "goal", chain = 2}}, allocator = context.temp_allocator)
  testing.expect(t, !ok)
}
