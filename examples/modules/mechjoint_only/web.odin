#+build js
package main

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import js "core:sys/wasm/js"
import "mjolnir/mechjoint"

main :: proc() {
  b := strings.builder_make(context.temp_allocator)
  for kind in mechjoint.Kind {
    text, shapes := obj(kind)
    name := strings.to_lower(fmt.tprint(kind), context.temp_allocator)
    fmt.sbprintfln(&b, "<p>%v: %d shapes in 3 sizes. <a download=\"%s.obj\" href=\"data:text/plain;base64,%s\">%s.obj</a></p>", kind, shapes, name, base64.encode(transmute([]u8)text, allocator = context.temp_allocator), name)
  }
  js.set_element_key_string("output", "innerHTML", strings.to_string(b))
}
