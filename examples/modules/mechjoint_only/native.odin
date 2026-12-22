#+build !js
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "mjolnir/mechjoint"

OUT :: "artifacts/modules/mechjoint_only/"

main :: proc() {
  os.make_directory_all(OUT)
  for kind in mechjoint.Kind {
    text, shapes := obj(kind)
    name := strings.to_lower(fmt.tprint(kind), context.temp_allocator)
    _ = os.write_entire_file(fmt.tprintf("%s%s.obj", OUT, name), text)
    fmt.printfln("%v: %d shapes in 3 sizes", kind, shapes)
  }
  fmt.printfln("wrote hinge, ball, turntable and rail .obj to %s", OUT)
}
