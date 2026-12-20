package mech

import "base:runtime"
import "core:bytes"
import "core:encoding/json"
import "core:mem"
import "core:reflect"
import "core:strconv"
import "core:strings"

// rig_load reads a rig from a .mech file (JSON) or a .mechb file (rig_pack), builds its nodes (rig_build) and compiles
// its drivers (rig_compile). A field a .mech leaves out is zero. Everything it makes is made with `allocator`: free
// that (an arena) to free the rig.
rig_load :: proc(data: []u8, allocator := context.allocator) -> (rig: Rig, error: string, ok: bool) {
  if bytes.has_prefix(data, transmute([]u8)string(MECHB_MAGIC)) do return rig_unpack(data, allocator)
  context.allocator = allocator
  if json.unmarshal(data, &rig, allocator = allocator) != nil do return rig, "not a .mech file", false
  rig_build(&rig)
  error, ok = rig_compile(&rig)
  return
}

// rig_save writes `rig` as the JSON of a .mech file: every field but those at zero, every number the shortest decimal
// that reads back the same, a line for each piece, driver, clip, curve and key.
rig_save :: proc(rig: Rig, allocator := context.allocator) -> (data: []u8, ok: bool) {
  b := strings.builder_make(allocator)
  lean(&b, rig) or_return
  strings.write_byte(&b, '\n')
  return b.buf[:], true
}

@(private = "file")
lean :: proc(b: ^strings.Builder, v: any) -> bool {
  parts := make([dynamic]string, context.temp_allocator)
  part :: proc(parts: ^[dynamic]string, key: string, v: any) -> bool {
    p := strings.builder_make(context.temp_allocator)
    if key != "" do strings.write_quoted_string(&p, key)
    if key != "" do strings.write_byte(&p, ':')
    lean(&p, v) or_return
    append(parts, strings.to_string(p))
    return true
  }
  #partial switch info in runtime.type_info_base(type_info_of(v.id)).variant {
  case runtime.Type_Info_Struct:
    for name, i in info.names[:info.field_count] {
      field := any{rawptr(uintptr(v.data) + info.offsets[i]), info.types[i].id}
      if reflect.struct_tag_get(reflect.Struct_Tag(info.tags[i]), "json") == "-" || zero(field) do continue
      part(&parts, name, field) or_return
    }
    inline := strings.join(parts[:], ",", context.temp_allocator)
    group(b, '{', parts[:], '}', strings.index_byte(inline, '\n') >= 0)
  case runtime.Type_Info_Array, runtime.Type_Info_Slice, runtime.Type_Info_Dynamic_Array:
    for i in 0 ..< reflect.length(v) do part(&parts, "", reflect.index(v, i)) or_return
    group(b, '[', parts[:], ']', reflect.is_struct(type_info_of(reflect.typeid_elem(v.id))))
  case runtime.Type_Info_Float:
    buf: [64]u8
    strings.write_string(b, strings.trim_prefix(strconv.write_float(buf[:], f64((^f32)(v.data)^), 'f', -1, 32), "+"))
  case:
    return json.marshal_to_builder(b, v, &{use_enum_names = true}) == nil
  }
  return true
}

@(private = "file")
zero :: proc(v: any) -> bool {
  #partial switch _ in runtime.type_info_base(type_info_of(v.id)).variant {
  case runtime.Type_Info_String, runtime.Type_Info_Slice, runtime.Type_Info_Dynamic_Array:
    return reflect.length(v) == 0
  case runtime.Type_Info_Float:
    return (^f32)(v.data)^ == 0
  }
  return mem.check_zero(mem.byte_slice(v.data, type_info_of(v.id).size))
}

// group writes an object or array of `parts`, each on its own line when `lines`: the records of a list, and what holds
// such a list.
@(private = "file")
group :: proc(b: ^strings.Builder, open: byte, parts: []string, close: byte, spread: bool) {
  lines := spread && len(parts) > 0
  strings.write_byte(b, open)
  if lines do strings.write_byte(b, '\n')
  strings.write_string(b, strings.join(parts, ",\n" if lines else ",", context.temp_allocator))
  if lines do strings.write_byte(b, '\n')
  strings.write_byte(b, close)
}
