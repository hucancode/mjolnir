// Mechjoint on its own: the hardware of a hinge, ball, turntable and rail in each size between two boxes, as one mesh per kind. The command line writes artifacts/modules/mechjoint_only/{hinge,ball,turntable,rail}.obj; the web page shows their sizes.
package main

import "core:fmt"
import "core:math/linalg"
import "core:strings"
import "mjolnir/mechjoint"

SPACING :: 3

parent_box :: proc() -> mechjoint.Box {
  return {{0, -0.9, 0}, {1.2, 1, 1.2}, false}
}

child_box :: proc() -> mechjoint.Box {
  return {{0, 0.9, 0}, {1.2, 1, 1.2}, false}
}

hardware :: proc(kind: mechjoint.Kind, size: mechjoint.Size) -> [dynamic]mechjoint.Shape {
  out := make([dynamic]mechjoint.Shape, context.temp_allocator)
  mechjoint.joint_make(kind, size, parent_box(), child_box(), &out)
  return out
}

// obj is the hardware and both boxes of `kind` in every size, side by side along x.
obj :: proc(kind: mechjoint.Kind) -> (text: string, shapes: int) {
  b := strings.builder_make(context.temp_allocator)
  first := 1
  place :: proc(b: ^strings.Builder, first: ^int, unit: mechjoint.Unit, m: mechjoint.Mat) {
    mesh := mechjoint.unit_mesh(unit, 0)
    for v in mesh.vertices {
      p := m * [4]f32{v.position.x, v.position.y, v.position.z, 1}
      fmt.sbprintfln(b, "v %f %f %f", p.x, p.y, p.z)
    }
    for i := 0; i + 2 < len(mesh.indices); i += 3 {
      fmt.sbprintfln(b, "f %d %d %d", first^ + int(mesh.indices[i]), first^ + int(mesh.indices[i + 1]), first^ + int(mesh.indices[i + 2]))
    }
    first^ += len(mesh.vertices)
  }
  for size, k in mechjoint.Size {
    at := linalg.matrix4_translate_f32([3]f32{f32(k) * SPACING, 0, 0})
    for box in ([2]mechjoint.Box{parent_box(), child_box()}) {
      place(&b, &first, .BOX, at * linalg.matrix4_translate_f32(box.centre) * linalg.matrix4_scale_f32(box.size))
    }
    for s in hardware(kind, size) {
      place(&b, &first, s.unit, at * s.local)
      shapes += 1
    }
  }
  return strings.to_string(b), shapes
}
