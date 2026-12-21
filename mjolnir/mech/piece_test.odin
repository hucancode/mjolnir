#+build !js
package mech

import "core:math"
import "core:math/linalg"
import "core:testing"

@(private = "file")
as_object :: proc(p: Piece, parent: Mat, values: [6]f32) -> Mat {
  r := euler_matrix({values[0], values[1], values[2]}, p.order)
  return parent * linalg.matrix4_translate_f32(p.rest_at) * euler_matrix(p.rest_turn, .XYZ) * linalg.matrix4_translate_f32({values[3], values[4], values[5]}) * r
}

@(private = "file")
near :: proc(a, b: Mat) -> bool {
  for i in 0 ..< 4 do for j in 0 ..< 4 do if abs(a[i, j] - b[i, j]) > 1e-4 do return false
  return true
}

// On the top face of a frame, U is z and V is x: x alone is a hinge, z alone a hinge the other way, y (the normal) a
// turntable, all three a ball.
Free :: bit_set[Axis;u8]
HINGE_X :: Free{.ROTATE_X}
HINGE_Z :: Free{.ROTATE_Z}
TURNTABLE :: Free{.ROTATE_Y}
BALL :: Free{.ROTATE_X, .ROTATE_Y, .ROTATE_Z}

// hung is a piece whose origin sits on the top face of its frame, free on `free`
@(private = "file")
hung :: proc(name: string, parent: i32, at: [3]f32, free: Free) -> Piece {
  return Piece{name = name, parent = parent, rest_at = at, unit = .BOX, centre = {0, -0.5, 0}, size = {0.4, 1, 0.4}, free = free}
}

@(private = "file")
upright :: proc(name: string, parent: i32, at: [3]f32, order: Euler, free: Free) -> Piece {
  p := hung(name, parent, at, free)
  p.rest_turn, p.order, p.pose = {0.2, 0.1, -0.3}, order, {0.4, -0.7, 0.9, 0.3, -0.2, 0.5}
  return p
}

@(private = "file")
build :: proc(pieces: []Piece, clips: []Clip = nil, drivers: []Driver = nil) -> Rig {
  rig, _, _ := rig_make(pieces, clips, drivers, context.temp_allocator)
  return rig
}

@(private = "file")
world_of :: proc(rig: Rig, values: []f32 = nil) -> []Mat {
  world := make([]Mat, len(rig.pieces), context.temp_allocator)
  pieces_world(rig, values if values != nil else rig_values(rig, context.temp_allocator), IDENTITY, world)
  return world
}

// a piece moves as its object does: parent, rest, location, then its three turns in the object's order, whatever it is free on
@(test)
test_a_piece_poses_as_its_object_does_in_every_euler_order :: proc(t: ^testing.T) {
  for order in Euler do for free in ([]Free{BALL, HINGE_X, TURNTABLE, {}}) {
    pieces := []Piece{upright("body", -1, {0, 1, 0}, order, {}), upright("arm", 0, {1, 0, 0}, order, free)}
    world := world_of(build(pieces))
    body := as_object(pieces[0], IDENTITY, {0.4, -0.7, 0.9, 0.3, -0.2, 0.5})
    arm := as_object(pieces[1], body, {0.4, -0.7, 0.9, 0.3, -0.2, 0.5})
    testing.expect(t, near(world[0], body), "the body is where its object is")
    testing.expect(t, near(world[1], arm), "the arm follows it")
  }
}

// the turns a piece is free on make its joint by where they stand about the face it hangs from: one in the face's plane
// is a hinge, the normal a turntable, two or more a ball; a free slide or a weld dresses nothing
@(test)
test_the_free_turns_decide_the_hardware :: proc(t: ^testing.T) {
  looks :: proc(free: Free) -> int {
    gap := Piece{name = "a", parent = 0, rest_at = {0, 0.2, 0}, unit = .BOX, centre = {0, -0.7, 0}, size = {0.4, 1, 0.4}, free = free}
    return len(build({{name = "base", parent = -1, unit = .BOX, centre = {0, -0.5, 0}, size = {1, 1, 1}}, gap}).nodes)
  }
  testing.expect_value(t, looks({}), 2)
  testing.expect_value(t, looks({.MOVE_X, .MOVE_Y, .MOVE_Z}), 2)
  testing.expect_value(t, looks(HINGE_X), looks(HINGE_Z))
  testing.expect(t, looks(HINGE_X) > 2 && looks(TURNTABLE) > 2 && looks(BALL) > 2)
  testing.expect(t, looks(HINGE_X) != looks(BALL), "a ball is dressed another way than a hinge")
  testing.expect_value(t, looks({.ROTATE_X, .MOVE_Y}), looks(HINGE_X))
}

// a locked axis keeps its authored value, and what code or a driver sets still moves it, as Blender's does
@(test)
test_a_locked_axis_holds_its_authored_value_until_posed :: proc(t: ^testing.T) {
  rig := build({{name = "base", parent = -1}, {name = "tab", parent = 0, pose = {0, 0, 0.5, 0, 0, 0}}})
  testing.expect(t, near(world_of(rig)[1], linalg.matrix4_rotate_f32(0.5, [3]f32{0, 0, 1})))
  values := rig_values(rig, context.temp_allocator)
  values[slot_of(1, .ROTATE_Z)] = 0
  testing.expect(t, near(world_of(rig, values)[1], IDENTITY))
}

// a clip names a piece and an axis; the curve binds to its slot
@(test)
test_a_curve_binds_to_the_slot_of_its_piece_and_axis :: proc(t: ^testing.T) {
  clip := Clip{name = "swing", curves = {{piece = "ball", axis = .ROTATE_Z}, {piece = "ball", axis = .ROTATE_X}}}
  rig := build({{name = "base", parent = -1}, hung("ball", 0, {}, BALL)}, {clip})
  testing.expect_value(t, rig.clips[0].curves[0].slot, i32(slot_of(1, .ROTATE_Z)))
  testing.expect_value(t, rig.clips[0].curves[1].slot, i32(slot_of(1, .ROTATE_X)))
}

// resizing a part never moves a piece: the look only dresses
@(test)
test_a_look_never_moves_a_piece :: proc(t: ^testing.T) {
  plain := world_of(build(joint(0.2, 0.2, HINGE_X)))
  big := joint(0.2, 0.2, HINGE_X)
  big[0].size.x, big[1].size = 3, {2, 2, 2}
  grown := world_of(build(big))
  for m, i in plain do testing.expect(t, near(m, grown[i]))
}

// a part is the pieces welded together: each of them with a look gives it one, in the frame of its head
@(test)
test_a_part_is_the_pieces_welded_together :: proc(t: ^testing.T) {
  rig := build({{name = "body", parent = -1, unit = .BOX, centre = {0, 1, 0}, size = {2, 2, 2}}, {name = "arm", parent = 0, rest_at = {3, 0, 0}, free = HINGE_X}, {name = "hand", parent = 1, rest_at = {0, -1, 0}, unit = .BOX, centre = {0, -0.5, 0}, size = {1, 1, 1}}, {name = "finger", parent = 2, rest_at = {0, -1, 0}, free = HINGE_X}})
  parts := rig_parts(rig)
  testing.expect_value(t, parts.head[2], 1)
  testing.expect_value(t, parts.head[3], 3)
  testing.expect_value(t, stand_on(parts, 0, 0), Box{{0, 1, 0}, {2, 2, 2}})
  testing.expect_value(t, stand_on(parts, 1, 2), Box{{0, -1.5, 0}, {1, 1, 1}})
}

// a part with no look is a link: a slab across the middle of its run to its pivot, as wide as the part it carries
@(test)
test_a_link_is_as_wide_as_the_part_it_carries :: proc(t: ^testing.T) {
  rig := build({{name = "base", parent = -1, unit = .BOX, centre = {0, 0.5, 0}, size = {1, 1, 1}}, {name = "link", parent = 0, rest_at = {0, 1, 0}, free = HINGE_X}, {name = "tip", parent = 1, rest_at = {0, 0.4, 0}, free = HINGE_X, unit = .BOX, centre = {0, 0.3, 0}, size = {0.4, 0.6, 0.2}}})
  testing.expect_value(t, stand_on(rig_parts(rig), 1, 1), Box{{0, 0.2, 0}, {0.4, 0, 0.2}})
}

// a .mech file loads into the rig its pieces make
@(test)
test_a_file_of_pieces_loads_as_a_rig :: proc(t: ^testing.T) {
  source := `{"pieces":[{"name":"body","parent":-1},{"name":"arm","parent":0,"rest_at":[1,0,0],"size":[1,1,1],"centre":[0,-0.5,0],"free":1}]}`
  rig, _, ok := rig_load(transmute([]u8)source, allocator = context.temp_allocator)
  testing.expect(t, ok)
  testing.expect_value(t, len(rig.pieces), 2)
  testing.expect_value(t, rig.pieces[1].free, HINGE_X)
  testing.expect(t, len(rig.nodes) > 1, "the arm has its look and its hardware")
}

// The joint of two parts: a parent whose top has `above` room for its half, and a child hung over it with `below` room,
// joined by a mate freeing `free`.
@(private = "file")
joint :: proc(above, below: f32, free: Free) -> []Piece {
  out := make([]Piece, 2, context.temp_allocator)
  out[0] = Piece{name = "parent", parent = -1, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}}
  out[1] = Piece{name = "child", parent = 0, rest_at = {0, 1 + above, 0}, unit = .BOX, centre = {0, below + 0.4, 0}, size = {0.4, 0.8, 0.4}, free = free}
  return out
}

// size of the plates of the child joint of `pieces`: its own, else from its joint face
@(private = "file")
plates :: proc(pieces: []Piece) -> (base, padding: f32) {
  rig := build(pieces)
  joint := joint_of(rig, rig_parts(rig), 1)
  reach := [2]f32{half_reach(joint.half[0]), half_reach(joint.half[1])}
  return mate_size(rig.pieces[1], joint.half[1].look, joint.half[1].face, min(reach[0], reach[1]))
}

// the length of a half is the room between its base and the pivot: it follows the gap of its own part, and a hinge with
// no gap is one pin through both parts
@(test)
test_a_half_runs_from_its_base_to_the_pivot :: proc(t: ^testing.T) {
  has :: proc(rig: Rig, piece: string, length: f32) -> bool {
    b, _ := piece_find(rig, piece)
    for n in rig.nodes do if int(n.piece) == b && n.unit == .BOX && abs(abs(n.local[1, 1]) - length) < 1e-4 do return true
    return false
  }
  for gaps in ([][2]f32{{0.15, 0.1}, {0.3, 0.2}}) {
    pieces := joint(gaps.x, gaps.y, HINGE_X)
    rig := build(pieces)
    base, _ := plates(pieces)
    testing.expect(t, has(rig, "child", gaps.y - base / 8), "the tang runs from its plate to the pivot")
    testing.expect(t, has(rig, "parent", gaps.x - base / 8), "the lugs run from theirs")
  }
  pulled := joint(0.15, 0.1, HINGE_X)
  pulled[1].rest_at.y += 0.05
  rig := build(pulled)
  base, _ := plates(pulled)
  testing.expect(t, has(rig, "parent", 0.2 - base / 8), "the lugs run to the pivot, not to the frame face")
  testing.expect(t, has(rig, "child", 0.1 - base / 8))
  rig = build(joint(0, 0, HINGE_X))
  testing.expect_value(t, len(rig.nodes), 3)
  testing.expect_value(t, rig.nodes[0].unit, Unit.CYLINDER)
}

// a joint is sized by its child's joint face, not by the face of the parent it stands on, which several children share
@(test)
test_a_joint_is_sized_by_its_child :: proc(t: ^testing.T) {
  thin, wide := joint(0.5, 0.5, HINGE_X), joint(0.5, 0.5, HINGE_X)
  wide[1].size.x, wide[1].size.z = 0.8, 0.8
  base_thin, _ := plates(thin)
  base_wide, _ := plates(wide)
  testing.expect(t, base_wide > 1.9 * base_thin)
  override := joint(0.5, 0.5, HINGE_X)
  override[1].mate = {base = 0.2, padding = 0.01}
  base, padding := plates(override)
  testing.expect_value(t, base, 0.2)
  testing.expect_value(t, padding, 0.01)
}

// plates are never wider than twice the room the joint has, however wide the child, and a padding too big for them is held
// to a quarter of the base so the tang keeps a width
@(test)
test_plates_fit_the_room_of_their_joint :: proc(t: ^testing.T) {
  roomy, _ := plates(joint(0.5, 0.5, HINGE_X))
  tight, _ := plates(joint(0.05, 0.05, HINGE_X))
  testing.expect(t, abs(roomy - 0.36) < 1e-5, "with room the plates take nine tenths of the side")
  testing.expect(t, abs(tight - 0.1) < 1e-5, "without, twice the room")
  fat := joint(0.5, 0.5, HINGE_X)
  fat[1].mate = {base = 0.2, padding = 0.5}
  base, padding := plates(fat)
  testing.expect_value(t, base, 0.2)
  testing.expect_value(t, padding, 0.05)
}

// the plates of a joint are discs where its child's look is round or its mate says so, boxes where it is not
@(test)
test_a_plate_is_a_disc_where_the_child_is_round_or_says_so :: proc(t: ^testing.T) {
  plate :: proc(unit: Unit, disc := false) -> Node {
    pieces := joint(0.2, 0.2, HINGE_X)
    pieces[1].unit = unit
    pieces[1].mate.disc = disc
    return build(pieces).nodes[0]
  }
  boxed, round, said := plate(.BOX), plate(.CONE), plate(.BOX, true)
  testing.expect_value(t, boxed.unit, Unit.BOX)
  testing.expect_value(t, round.unit, Unit.CYLINDER)
  testing.expect_value(t, said, round)
  testing.expect_value(t, boxed.local[0, 0], round.local[0, 0])
}

// a turntable has no look of its own: with no gap it draws nothing, with a gap one stem on each part
@(test)
test_a_turntable_draws_a_stem_across_its_gap :: proc(t: ^testing.T) {
  testing.expect_value(t, len(build(joint(0, 0, TURNTABLE)).nodes), 2)
  rig := build(joint(0.2, 0.2, TURNTABLE))
  testing.expect_value(t, len(rig.nodes), 4)
  for n in rig.nodes[:2] {
    testing.expect_value(t, n.unit, Unit.CYLINDER)
    testing.expect(t, abs(abs(n.local[1, 1]) - 0.2) < 1e-4)
  }
}

@(private = "file")
faults :: proc(pieces: []Piece) -> (out: bit_set[Fault]) {
  problems := make([dynamic]Problem, context.temp_allocator)
  rig := build(pieces)
  joint_faults(rig, rig_joints(rig, rig_parts(rig)), &problems)
  for p in problems do out += {p.fault}
  return
}

// parts that overlap are pinned: one pin through both, as long as the wider is, however many parts' hinges it is
@(test)
test_a_hinge_with_no_room_is_one_pin_through_both_parts :: proc(t: ^testing.T) {
  pieces := joint(0, 0, HINGE_X)
  pieces[1].rest_at.y -= 0.1
  testing.expect_value(t, faults(pieces), bit_set[Fault]{})
  rig := build(pieces)
  pins := 0
  for n in rig.nodes do if n.unit == .CYLINDER {
    pins += 1
    testing.expect(t, abs(linalg.length(n.local[1].xyz) - 0.4) < 1e-4)
  }
  testing.expect_value(t, pins, 1)
}

// joint faults are what the engine never refuses: a hinge turned to its parent's normal, and a ball with no room
@(test)
test_a_joint_fault_tells_a_misfit_from_a_fit :: proc(t: ^testing.T) {
  testing.expect_value(t, faults(joint(0.15, 0.15, HINGE_X)), bit_set[Fault]{})
  testing.expect_value(t, faults(joint(0.15, 0.15, BALL)), bit_set[Fault]{})
  testing.expect_value(t, faults(joint(0.15, 0.15, {})), bit_set[Fault]{})
  testing.expect_value(t, faults(joint(0, 0, TURNTABLE)), bit_set[Fault]{})
  testing.expect_value(t, faults(joint(0, 0, HINGE_X)), bit_set[Fault]{})
  turned := joint(0.15, 0.15, HINGE_X)
  turned[1].rest_turn = {0, 0, math.PI / 2}
  testing.expect_value(t, faults(turned), bit_set[Fault]{.MISALIGNED})
}

// a hinge turned about its parent's face normal keeps one axis: the pins of both halves are coaxial in the world
@(test)
test_a_hinge_turned_about_its_normal_keeps_its_pins_coaxial :: proc(t: ^testing.T) {
  pieces := joint(0.15, 0.15, HINGE_X)
  pieces[1].rest_turn = {0, 0.6, 0}
  rig := build(pieces)
  world := world_of(rig)
  axis: [3]f32
  for n in rig.nodes do if n.unit == .CYLINDER {
    along := linalg.normalize(mat_vector(world[n.piece] * n.local, {0, 1, 0}))
    if axis == 0 do axis = along
    testing.expect(t, abs(linalg.dot(along, axis)) > 0.9999, "every pin lies along the hinge")
  }
  testing.expect(t, axis != 0)
}

// a part with the pivot at its middle has no face to stand hardware on: a gimbal of pieces at one pivot is dressed only on its
// outer parts (the middle joint stands on the part above its links, turning with the link it hangs from), and is never misaligned
@(test)
test_a_gimbal_is_dressed_only_on_its_outer_parts :: proc(t: ^testing.T) {
  pieces := []Piece{
    {name = "base", parent = -1, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}},
    {name = "yaw", parent = 0, rest_at = {0, 1.2, 0}, free = TURNTABLE},
    {name = "pitch", parent = 1, free = HINGE_X},
    {name = "arm", parent = 2, free = HINGE_Z, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}},
  }
  testing.expect_value(t, faults(pieces), bit_set[Fault]{})
  rig := build(pieces)
  testing.expect(t, len(rig.nodes) > 3)
  carried: bool
  for n in rig.nodes do carried ||= n.piece == 1 || n.piece == 2
  testing.expect(t, carried, "a half standing above the links turns with the link it hangs from")
}

// a half stands on the look of the piece it hangs from where that has one, else on its part's housing: the look of its head,
// or the box around the looks welded to it
@(test)
test_a_half_stands_on_the_look_of_the_piece_it_hangs_from_else_the_housing :: proc(t: ^testing.T) {
  pieces := []Piece{
    {name = "body", parent = -1, unit = .BOX, centre = {0, 0.5, 0}, size = {2, 1, 0.4}},
    {name = "pad", parent = 0, unit = .BOX, centre = {0, 1.5, 0}, size = {0.4, 1, 0.4}},
    {name = "top", parent = 1, rest_at = {0, 2.5, 0}, free = HINGE_X, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}},
    {name = "side", parent = 0, rest_at = {1.5, 0.5, 0}, rest_turn = {0, 0, -math.PI / 2}, free = HINGE_X, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}},
    {name = "frame", parent = -1},
    {name = "left", parent = 4, unit = .BOX, centre = {-1, 0.5, 0}, size = {0.4, 1, 0.4}},
    {name = "right", parent = 4, unit = .BOX, centre = {1, 0.5, 0}, size = {0.4, 1, 0.4}},
    {name = "hung", parent = 4, rest_at = {0, 2, 0}, free = HINGE_X, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}},
  }
  rig := build(pieces)
  parts := rig_parts(rig)
  top, side, hung := joint_of(rig, parts, 2), joint_of(rig, parts, 3), joint_of(rig, parts, 7)
  testing.expect_value(t, top.half[0].look, Box{{0, 1.5, 0}, {0.4, 1, 0.4}})
  testing.expect_value(t, half_reach(top.half[0]), f32(0.5))
  testing.expect_value(t, side.half[0].look, Box{{0, 0.5, 0}, {2, 1, 0.4}})
  testing.expect_value(t, half_reach(side.half[0]), f32(0.5))
  testing.expect(t, abs(hung.half[0].look.size.x - 2.4) < 1e-5 && hung.half[0].look.centre == {0, 0.5, 0}, "the box around the left and right")
}

// a ball joint with room is a sphere on one part held in a bigger bowl on the other, each on its own plate
@(test)
test_a_ball_is_a_sphere_in_a_bigger_bowl :: proc(t: ^testing.T) {
  rig := build(joint(0.6, 0.6, BALL))
  size :: proc(n: Node) -> f32 {return linalg.length(mat_vector(n.local, {1, 0, 0}))}
  bowl, ball: Node
  for n in rig.nodes {
    bowl = n if n.unit == .BOWL else bowl
    ball = n if n.unit == .SPHERE else ball
  }
  testing.expect_value(t, bowl.unit, Unit.BOWL)
  testing.expect_value(t, ball.unit, Unit.SPHERE)

  testing.expect(t, size(bowl) > size(ball))
  testing.expect(t, abs(mat_position(bowl.local).y - 1.6) < 1e-4 && linalg.length(mat_position(ball.local)) < 1e-4, "both are centred on the pivot")
}

// a hidden joint has no hardware, whatever its room
@(test)
test_a_hidden_joint_draws_nothing :: proc(t: ^testing.T) {
  for free in ([]Free{HINGE_X, TURNTABLE, BALL}) {
    pieces := joint(0.3, 0.3, free)
    visible := len(build(pieces).nodes)
    pieces[1].mate.hidden = true
    testing.expect(t, len(build(pieces).nodes) < visible)
    testing.expect_value(t, len(build(pieces).nodes), 2)
  }
}

// a ball with no room for its socket is a bare sphere on the pivot
@(test)
test_a_ball_with_no_room_is_a_sphere_on_the_pivot :: proc(t: ^testing.T) {
  for pieces in ([][]Piece{joint(0, 0.15, BALL), sunk_ball()}) {
    rig := build(pieces)
    spheres: int
    for n in rig.nodes do if n.unit == .SPHERE {
      spheres += 1
      testing.expect(t, linalg.length(mat_position(n.local)) < 1e-4)
    }
    testing.expect_value(t, spheres, 1)
    testing.expect_value(t, len(rig.nodes), 3)
  }
}

@(private = "file")
sunk_ball :: proc() -> []Piece {
  pieces := joint(0.15, 0.15, BALL)
  pieces[1].rest_at.y -= 0.2
  return pieces
}

// hardware only dresses: the mate's sizes change the nodes and leave every piece where it was
@(test)
test_a_mates_size_never_moves_a_piece :: proc(t: ^testing.T) {
  build_with :: proc(base, padding: f32) -> (world: []Mat, nodes: int) {
    pieces := joint(0.2, 0.2, BALL)
    pieces[1].mate = {base = base, padding = padding}
    rig := build(pieces)
    return world_of(rig), len(rig.nodes)
  }
  plain, nodes := build_with(0, 0)
  for base in ([]f32{0.1, 0.25}) do for padding in ([]f32{0.005, 0.03}) {
    world, count := build_with(base, padding)
    for m, i in world do testing.expect(t, near(m, plain[i]))
    testing.expect_value(t, count, nodes)
  }
}

// a joint's halves are each locked to a part: the parent's half stays on the parent and sits on the pivot wherever the
// child turns, the child's half rides the child
@(test)
test_hardware_halves_ride_their_own_part :: proc(t: ^testing.T) {
  rig := build(joint(0.2, 0.2, HINGE_X))
  values := rig_values(rig, context.temp_allocator)
  values[slot_of(1, .ROTATE_X)] = 1.1
  world := world_of(rig, values)
  origin := world[1] * [4]f32{0, 0, 0, 1}
  on_parent, on_child, on_pivot: int
  for n in rig.nodes {
    if n.piece == 0 && n.unit == .CYLINDER {
      on_parent += 1
      centre := world[0] * (n.local * [4]f32{0, 0, 0, 1})
      if abs(centre.y - origin.y) < 1e-4 do on_pivot += 1
    }
    if n.piece == 1 do on_child += 1
  }
  testing.expect(t, on_child > 1 && on_pivot > 0, "both halves exist and the parent's pin and discs are on the pivot")
  testing.expect(t, on_parent > on_pivot - 1)
}

// a stack of joints is empty parts: each half stands on the middle plane of the part it is on, the two base plates back to back
@(test)
test_an_empty_part_between_two_joints_has_just_its_two_halves :: proc(t: ^testing.T) {
  pieces := []Piece{
    {name = "base", parent = -1, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 1, 0.4}},
    {name = "middle", parent = 0, rest_at = {0, 1.2, 0}, free = HINGE_X},
    {name = "tip", parent = 1, rest_at = {0, 0.4, 0}, unit = .BOX, centre = {0, 0.5, 0}, size = {0.4, 0.4, 0.4}, free = HINGE_X},
  }
  testing.expect_value(t, faults(pieces), bit_set[Fault]{})
  rig := build(pieces)
  plate: [2]f32
  count: int
  base, _ := plates(pieces)
  for n in rig.nodes do if n.piece == 1 && n.unit == .BOX && abs(abs(n.local[1, 1]) - base / 8) < 1e-4 {
    plate[count % 2] = n.local[1, 3]
    count += 1
  }
  testing.expect_value(t, count, 2)
  testing.expect(t, abs(abs(plate[0] - plate[1]) - base / 8) < 1e-4, "the plates touch at the middle")
}

@(private = "file")
creature :: proc(tail_stop: f32) -> []Piece {
  out := make([]Piece, 4, allocator = context.temp_allocator)
  out[0] = Piece{name = "body", parent = -1, unit = .BOX, size = {1, 0.6, 2}}
  out[1] = Piece{name = "leg", parent = 0, rest_at = {0.4, -0.3, 0.6}, lo = {0 = -0.3}, hi = {0 = 0.3}, free = HINGE_X, unit = .BOX, centre = {0, -0.4, 0}, size = {0.2, 0.8, 0.2}}
  out[2] = Piece{name = "tail", parent = 0, rest_at = {0, 0, -1}, lo = {1 = -tail_stop}, hi = {1 = tail_stop}, free = TURNTABLE, unit = .BOX, centre = {0, 0, -0.5}, size = {0.2, 0.2, 1}}
  out[3] = Piece{name = "bumper", parent = 0, rest_at = {0.6, 0, -0.6}, unit = .BOX, size = {0.2, 0.4, 0.8}}
  return out
}

// a part is judged on its own: a tail that swings into the bumper beside it fails, and the leg still passes
@(test)
test_a_part_is_checked_alone :: proc(t: ^testing.T) {
  testing.expect_value(t, len(rig_check(build(creature(0.2)), context.temp_allocator)), 0)
  rig := build(creature(3))
  problems := rig_check(rig, context.temp_allocator)
  testing.expect(t, len(problems) > 0, "the tail meets the bumper before its stop")
  for p in problems {
    testing.expect_value(t, p.piece, "tail")
    testing.expect_value(t, p.fault, Fault.BLOCKED)
  }
}

@(private = "file")
swing :: proc(name: string, piece: string, axis: Axis, to: f32) -> Clip {
  curves := make([]Curve, 1, allocator = context.temp_allocator)
  keys := make([]Key, 2, allocator = context.temp_allocator)
  keys[0] = {frame = 0, value = 0, interpolation = .LINEAR}
  keys[1] = {frame = 24, value = to, interpolation = .LINEAR}
  curves[0] = {piece = piece, axis = axis, count = 2}
  return {name = name, fps = 24, fps_base = 1, range = {0, 24}, curves = curves, keys = keys}
}

// parts are clips of their own pieces and mix by slot: dropping the tail's clip leaves the leg's values as they were
@(test)
test_a_part_clip_mixes_without_touching_the_others :: proc(t: ^testing.T) {
  clips := []Clip{swing("leg.walk", "leg", .ROTATE_X, 0.2), swing("tail.wave", "tail", .ROTATE_Y, 0.9)}
  rig := build(creature(0.2), clips)
  leg, _ := piece_slot(rig, "leg", .ROTATE_X)
  tail, _ := piece_slot(rig, "tail", .ROTATE_Y)
  pose :: proc(rig: Rig, with_tail: bool) -> []f32 {
    values := rig_values(rig, allocator = context.temp_allocator)
    plays := make([dynamic]Play, allocator = context.temp_allocator)
    for clip, i in rig.clips do if with_tail || clip.name == "leg.walk" {
      append(&plays, Play{i, 0.5, 1, false, false})
    }
    mix(rig, plays[:], values)
    return values
  }
  both, leg_only := pose(rig, true), pose(rig, false)
  testing.expect_value(t, both[leg], leg_only[leg])
  testing.expect(t, abs(both[leg]) > 0.05, "the leg moves")
  testing.expect(t, abs(both[tail]) > 0.2 && leg_only[tail] == 0, "the tail moves only with its clip")
}

@(private = "file")
joint_problems :: proc(rig: Rig) -> []Problem {
  problems := make([dynamic]Problem, context.temp_allocator)
  joint_faults(rig, rig_joints(rig, rig_parts(rig)), &problems)
  return problems[:]
}

@(test)
test_the_example_puppets_have_sound_mates_and_rigs :: proc(t: ^testing.T) {
  puppets := [?]string {
    #load("../../examples/creative/mech/assets/humanoid.mech", string),
    #load("../../examples/creative/mech/assets/quadruped.mech", string),
    #load("../../examples/creative/mech/assets/spider.mech", string),
    #load("../../examples/creative/mech/assets/winged.mech", string),
  }
  for text in puppets {
    rig, _, ok := rig_load(transmute([]u8)text, context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(rig_check(rig, context.temp_allocator)), 0)
  }
}

// a piece with no parent is a control: it moves on its own, whatever else is in the rig
@(test)
test_a_rig_may_have_several_roots :: proc(t: ^testing.T) {
  rig := build({{name = "body", parent = -1}, {name = "look", parent = -1}})
  values := rig_values(rig, context.temp_allocator)
  values[slot_of(1, .MOVE_X)] = 2
  world := world_of(rig, values)
  testing.expect_value(t, world[1][0, 3], 2)
  testing.expect_value(t, world[0][0, 3], 0)
}

// a driver in a file reads one piece's axis and sets another's
@(test)
test_a_driver_sets_an_axis_from_another_piece :: proc(t: ^testing.T) {
  pieces := []Piece{{name = "base", parent = -1}, hung("arm", 0, {}, HINGE_X), {name = "look", parent = -1}}
  drivers := []Driver{{piece = "arm", axis = .ROTATE_X, expression = "yaw * 2", vars = {{name = "yaw", piece = "look", axis = .ROTATE_Y}}}}
  rig, _, ok := rig_make(pieces, nil, drivers, context.temp_allocator)
  testing.expect(t, ok)
  values := rig_values(rig, context.temp_allocator)
  values[slot_of(2, .ROTATE_Y)] = 0.25
  rig_drive(rig, values)
  testing.expect_value(t, values[slot_of(1, .ROTATE_X)], 0.5)
}

// the build-up works on any rig of pieces: before it starts every node is away from where it belongs
@(test)
test_a_pieces_rig_assembles :: proc(t: ^testing.T) {
  rig := build(joint(0.2, 0.2, HINGE_X))
  world := world_of(rig)
  live := make([]Mat, len(rig.nodes), context.temp_allocator)
  placed := make([]Mat, len(rig.nodes), context.temp_allocator)
  nodes_world(rig, world, live)
  assemble(rig, world, live, world, 0, ASSEMBLY, placed)
  for i in 0 ..< len(live) do testing.expect(t, !near(placed[i], live[i]))
}

// the hexapods are joined by mates that fit, each with room for its hardware
@(test)
test_the_creatures_have_sound_mates :: proc(t: ^testing.T) {
  creatures := [?]string {
    #load("../../examples/creative/hexapod/assets/hexapod.mech", string),
    #load("../../examples/creative/hexapod/assets/quadrupod.mech", string),
    #load("../../examples/creative/hexapod/assets/octopod.mech", string),
    #load("../../examples/creative/tiger/assets/tiger.mech", string),
  }
  for text in creatures {
    rig, _, ok := rig_load(transmute([]u8)text, context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(joint_problems(rig)), 0)
  }
}

// the creatures of the creative examples load as pieces, drivers and clips included, and the build-up scatters their nodes
@(test)
test_the_creature_assets_load_and_assemble :: proc(t: ^testing.T) {
  creatures := [?]string {
    #load("../../examples/creative/dragon/assets/dragon.mech", string),
    #load("../../examples/creative/tiger/assets/tiger.mech", string),
    #load("../../examples/creative/hexapod/assets/hexapod.mech", string),
    #load("../../examples/creative/hexapod/assets/quadrupod.mech", string),
    #load("../../examples/creative/hexapod/assets/octopod.mech", string),
    #load("../../examples/creative/phoenix/assets/phoenix.mech", string),
  }
  for text in creatures {
    rig, _, ok := rig_load(transmute([]u8)text, context.temp_allocator)
    testing.expect(t, ok)
    world := world_of(rig)
    live := make([]Mat, len(rig.nodes), context.temp_allocator)
    placed := make([]Mat, len(rig.nodes), context.temp_allocator)
    nodes_world(rig, world, live)
    assemble(rig, world, live, world, 0, ASSEMBLY, placed)
    moved := 0
    for i in 0 ..< len(live) do if !near(placed[i], live[i]) do moved += 1
    testing.expect(t, moved * 10 > len(live) * 9)
  }
}
