#+build !js
package mechjoint

import "../geometry"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:testing"

// What a joint's hardware promises, whatever the boxes it joins and its kind and size:
//   seated     the boxes and every shape form one connected piece: nothing floats, and the hardware holds the parts together
//   in bounds  a shape is no wider than the face of the box it rides, and a pin than both
//   clear      the hardware of one side never reaches into the other's box, short of what stands on the pivot
//   free       as the child moves through the joint's motion its hardware never meets the parent's, short of the pivot's own
//   pivot      a hinge's pin and a ball lie on the pivot, a hinge's pin along x
//   tight      shrunk to the room it has, it keeps all of the above, and joint_room says how much more room it wanted

@(private = "file")
Aabb :: struct {
  low, high: [3]f32,
}

@(private = "file")
bounds :: proc(unit: Unit, param: f32, m: Mat) -> (b: Aabb) {
  mesh := unit_mesh(unit, param)
  defer geometry.mesh_destroy(mesh)
  b = {{max(f32), max(f32), max(f32)}, {-max(f32), -max(f32), -max(f32)}}
  for v in mesh.vertices {
    p := (m * [4]f32{v.position.x, v.position.y, v.position.z, 1}).xyz
    b.low, b.high = linalg.min(b.low, p), linalg.max(b.high, p)
  }
  return
}

@(private = "file")
box_bounds :: proc(b: Box) -> Aabb {
  return {b.centre - b.size / 2, b.centre + b.size / 2}
}

// meets is whether two boxes share volume (not merely a face), or touch where `touching`.
@(private = "file")
meets :: proc(a, b: Aabb, margin: f32) -> bool {
  for i in 0 ..< 3 do if a.low[i] > b.high[i] + margin || b.low[i] > a.high[i] + margin do return false
  return true
}

// shape_bounds is where a shape is in its own half's frame, or in the parent's when `turn` is how far the child's frame is turned
// from it about x, after `move`.
@(private = "file")
shape_bounds :: proc(s: Shape, move: Mat = Mat(1), turn: f32 = 0) -> Aabb {
  return bounds(s.unit, s.param, move * (linalg.matrix4_rotate_f32(turn, {1, 0, 0}) if s.child else Mat(1)) * s.local)
}

// child_bounds is the child's box in the parent's frame.
@(private = "file")
child_bounds :: proc(c: Case) -> Aabb {
  b := c.child
  low, high := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
  for k in 0 ..< 8 {
    corner := b.centre + b.size * ([3]f32{f32(k & 1), f32(k >> 1 & 1), f32(k >> 2 & 1)} - 0.5)
    p := (linalg.matrix4_rotate_f32(c.turn, {1, 0, 0}) * [4]f32{corner.x, corner.y, corner.z, 1}).xyz
    low, high = linalg.min(low, p), linalg.max(high, p)
  }
  return {low, high}
}

@(private = "file")
Case :: struct {
  name:          string,
  parent, child: Box,
  turn:          f32, // how far the child's frame is turned about x from the parent's
}

// the boxes are given in the joint's frame: the parent below the pivot, the child above
@(private = "file")
CASES := [?]Case {
  {"roomy", {{0, -1.5, 0}, {2, 1, 2}, false}, {{0, 1.5, 0}, {2, 1, 2}, false}, 0},
  {"tight", {{0, -0.25, 0}, {2, 0.4, 2}, false}, {{0, 0.3, 0}, {2, 0.4, 2}, false}, 0},
  {"touching", {{0, -0.5, 0}, {2, 1, 2}, false}, {{0, 0.5, 0}, {2, 1, 2}, false}, 0},
  {"narrower child", {{0, -1.3, 0}, {2, 1, 2}, false}, {{0, 1.3, 0}, {0.8, 1, 1.2}, false}, 0},
  {"round", {{0, -1.1, 0}, {1.5, 1, 1.5}, true}, {{0, 1.1, 0}, {1, 1, 1}, true}, 0},
  {"child off to the side", {{0, -1.3, 0}, {2, 1, 2}, false}, {{0.4, 1.3, -0.2}, {1.4, 1, 1}, false}, 0},
  {"elbow", {{0, -1.5, 0}, {2, 1, 2}, false}, {{0, 0, 1.5}, {2, 2, 1}, false}, 0},
  {"turned child", {{0, -1.5, 0}, {2, 1, 2}, false}, {{0, 1.5, 0}, {0.6, 1, 0.6}, false}, 1.0},
  {"uneven room", {{0, -0.2, 0}, {2, 0.3, 2}, false}, {{0, 1.2, 0}, {2, 1, 2}, false}, 0},
}

@(private = "file")
shapes :: proc(kind: Kind, size: Size, c: Case) -> []Shape {
  out := make([dynamic]Shape, context.temp_allocator)
  joint_make(kind, size, c.parent, c.child, &out)
  return out[:]
}

// every kind and size over every case
@(private = "file")
each :: proc(t: ^testing.T, check: proc(t: ^testing.T, kind: Kind, size: Size, c: Case, made: []Shape, label: string)) {
  for kind in Kind do for size in Size do for c in CASES {
    check(t, kind, size, c, shapes(kind, size, c), fmt.tprintf("%v %v, %s", kind, size, c.name))
  }
}

@(test)
seated :: proc(t: ^testing.T) {
  each(t, proc(t: ^testing.T, kind: Kind, size: Size, c: Case, made: []Shape, label: string) {
    if len(made) == 0 do return
    items := make([]Aabb, len(made) + 2, context.temp_allocator)
    items[0], items[1] = box_bounds(c.parent), child_bounds(c)
    for s, i in made do items[i + 2] = shape_bounds(s, turn = c.turn)
    seen := make([]bool, len(items), context.temp_allocator)
    seen[0] = true
    for changed := true; changed; {
      changed = false
      for a, i in items do if seen[i] do for b, j in items do if !seen[j] && meets(a, b, TOUCH) {
        seen[j], changed = true, true
      }
    }
    for s, i in seen do testing.expectf(t, s, "%s: item %d floats", label, i)
  })
}

// over is whether shape bounds `s` are no wider than the face `box` offers the pivot, across it.
@(private = "file")
over :: proc(s: Aabb, box: Box, fallback: f32) -> bool {
  _, normal := exit(box, fallback)
  for a in 0 ..< 3 do if a != normal && s.high[a] - s.low[a] > box.size[a] + TOUCH do return false
  return true
}

@(test)
in_bounds :: proc(t: ^testing.T) {
  each(t, proc(t: ^testing.T, kind: Kind, size: Size, c: Case, made: []Shape, label: string) {
    for s, i in made {
      b := shape_bounds(s)
      if s.pivot && kind == .HINGE {
        testing.expectf(t, over(b, c.parent, 1) && over(b, c.child, -1), "%s: pin %d overhangs a face", label, i)
      } else if s.pivot {
        continue
      } else {
        testing.expectf(t, over(b, c.child if s.child else c.parent, -1 if s.child else 1), "%s: shape %d overhangs its face", label, i)
      }
    }
  })
}

@(test)
keeps_clear :: proc(t: ^testing.T) {
  each(t, proc(t: ^testing.T, kind: Kind, size: Size, c: Case, made: []Shape, label: string) {
    for s, i in made do if !s.pivot {
      b := shape_bounds(s, turn = c.turn)
      other := child_bounds(c) if !s.child else box_bounds(c.parent)
      testing.expectf(t, !meets(b, shrunk(other), 0), "%s: shape %d reaches into the other box", label, i)
    }
  })
}

// shrunk is a box a hair smaller, so a face touching it does not meet it.
@(private = "file")
shrunk :: proc(a: Aabb) -> Aabb {
  return {a.low + 2 * TOUCH, a.high - 2 * TOUCH}
}

// the child's move through its joint's motion
@(private = "file")
motion :: proc(kind: Kind, k: int, steps: int, reach: f32) -> Mat {
  u := f32(k) / f32(steps) * 2 - 1
  switch kind {
  case .HINGE:
    return linalg.matrix4_rotate_f32(u * math.PI / 2, {1, 0, 0})
  case .TURNTABLE:
    return linalg.matrix4_rotate_f32(u * math.PI, {0, 1, 0})
  case .BALL:
    return linalg.matrix4_rotate_f32(u * math.PI / 6, {0, 0, 1})
  case .RAIL:
    return linalg.matrix4_translate_f32({u * reach, 0, 0})
  }
  return Mat(1)
}

// rides is whether a shape stands on its box's face: a plate turns with its part, which the rig's own check sees to.
@(private = "file")
rides :: proc(s: Shape, c: Case) -> bool {
  face := box_bounds(c.child if s.child else c.parent)
  b := shape_bounds(s)
  return meets(b, face, TOUCH)
}

// opposed is whether the boxes stand on faces that face each other along y.
@(private = "file")
opposed :: proc(c: Case) -> bool {
  for box, k in ([2]Box{c.parent, c.child}) {
    if _, axis := exit(box, 1 if k == 0 else -1); axis != 1 do return false
  }
  return true
}

@(test)
moves_free :: proc(t: ^testing.T) {
  each(t, proc(t: ^testing.T, kind: Kind, size: Size, c: Case, made: []Shape, label: string) {
    // only a hinge turns about an axis in its faces, so only it moves free on faces that are not opposite or a child turned
    // from its parent: a rail, turntable or ball stand on opposite faces, aligned
    if kind != .HINGE && (c.turn != 0 || !opposed(c)) do return
    STEPS :: 8
    for k in 0 ..= STEPS {
      move := motion(kind, k, STEPS, c.parent.size.x / 2)
      for a, i in made do if a.child && !a.pivot && (kind == .RAIL || !rides(a, c)) do for b, j in made do if !b.child && !b.pivot && (kind == .RAIL || !rides(b, c)) {
        testing.expectf(t, !meets(shape_bounds(a, move, c.turn), shrunk(shape_bounds(b, turn = c.turn)), 0), "%s: shapes %d and %d meet at step %d", label, i, j, k)
      }
    }
  })
}

@(test)
pivot :: proc(t: ^testing.T) {
  each(t, proc(t: ^testing.T, kind: Kind, size: Size, c: Case, made: []Shape, label: string) {
    for s, i in made do if s.pivot {
      b := shape_bounds(s)
      middle := (b.low + b.high) / 2
      #partial switch kind {
      case .HINGE:
        testing.expectf(t, linalg.length(middle) < 1e-3, "%s: pin %d is off the pivot", label, i)
        testing.expectf(t, b.high.x - b.low.x > b.high.y - b.low.y, "%s: pin %d is not along x", label, i)
      case .BALL:
        testing.expectf(t, linalg.length(middle) < 1e-3, "%s: ball %d is off the pivot", label, i)
      }
    }
  })
}

@(test)
rail_lies_along_x :: proc(t: ^testing.T) {
  c := CASES[0]
  made := shapes(.RAIL, .M, c)
  bar := shape_bounds(made[0])
  testing.expect(t, bar.high.x - bar.low.x > 3 * (bar.high.z - bar.low.z), "the track is long and narrow")
  testing.expect(t, abs(bar.low.x + c.parent.size.x / 2) < 1e-3 && abs(bar.high.x - c.parent.size.x / 2) < 1e-3, "it spans the parent's face")
}

@(test)
tight_room_shrinks_hardware :: proc(t: ^testing.T) {
  roomy, tight := CASES[0], CASES[1]
  width :: proc(made: []Shape) -> (w: f32) {
    for s in made do if !s.pivot {
      b := shape_bounds(s)
      w = max(w, b.high.x - b.low.x)
    }
    return
  }
  for kind in ([]Kind{.HINGE, .BALL, .TURNTABLE}) {
    testing.expectf(t, width(shapes(kind, .L, tight)) < width(shapes(kind, .L, roomy)), "%v plates shrink to the room", kind)
  }
}

@(test)
joint_room_says_how_much_more_was_wanted :: proc(t: ^testing.T) {
  roomy, tight := CASES[0], CASES[1]
  for kind in ([]Kind{.HINGE, .BALL, .TURNTABLE}) {
    testing.expectf(t, joint_room(kind, .L, roomy.parent, roomy.child) == 0, "%v fits where there is room", kind)
    large := joint_room(kind, .L, tight.parent, tight.child)
    small := joint_room(kind, .S, tight.parent, tight.child)
    testing.expectf(t, large > 0 && small < large, "%v: a smaller size wants less than a larger", kind)
  }
  testing.expect(t, joint_room(.RAIL, .L, tight.parent, tight.child) == 0, "a rail wants no room")
}

@(test)
no_face_no_hardware :: proc(t: ^testing.T) {
  parent := Box{{5, -5, 0}, {1, 1, 1}, false}
  child := Box{{0, 0.5, 0}, {1, 1, 1}, false}
  for kind in Kind {
    made := make([dynamic]Shape, context.temp_allocator)
    joint_make(kind, .M, parent, child, &made)
    testing.expectf(t, len(made) == 0, "%v: a pivot off the parent's face has nothing to stand on", kind)
  }
}

@(test)
hardware_stands_where_there_is_room :: proc(t: ^testing.T) {
  for kind in Kind do for size in Size {
    testing.expectf(t, len(shapes(kind, size, CASES[0])) > 0, "%v %v: nothing made between boxes with room", kind, size)
  }
  for kind in ([]Kind{.HINGE, .BALL}) {
    testing.expectf(t, len(shapes(kind, .M, CASES[2])) > 0, "%v: boxes touching at the pivot still get a bare pin or orb", kind)
  }
}
