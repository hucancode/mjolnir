package mech

import "base:intrinsics"
import "base:runtime"
import "core:bytes"
import "core:mem"
import "core:reflect"
import "core:slice"

MECHB_MAGIC :: "MECHB"

// rig_pack writes `rig` as a .mechb file: the same fields as its .mech, in order, without names. Integers are zigzag
// varints and floats the varint of their bytes reversed, so a round number is a byte or two.
rig_pack :: proc(rig: Rig, allocator := context.allocator) -> []u8 {
  out := make([dynamic]u8, allocator)
  append(&out, MECHB_MAGIC)
  put(&out, rig)
  return out[:]
}

// rig_unpack reads a rig from a .mechb file, builds its nodes (rig_build) and compiles its drivers (rig_compile). Everything it makes is made with
// `allocator`: free that (an arena) to free the rig.
rig_unpack :: proc(data: []u8, allocator := context.allocator) -> (rig: Rig, error: string, ok: bool) {
  if !bytes.has_prefix(data, transmute([]u8)string(MECHB_MAGIC)) do return rig, "not a .mechb file", false
  r := Reader{data[len(MECHB_MAGIC):], allocator, true}
  take(&r, rig)
  if !r.ok || len(r.data) != 0 do return rig, "a .mechb file that ends too soon or runs on", false
  context.allocator = allocator
  rig_build(&rig)
  error, ok = rig_compile(&rig)
  return
}

@(private = "file")
put :: proc(out: ^[dynamic]u8, v: any) {
  #partial switch info in runtime.type_info_core(type_info_of(v.id)).variant {
  case runtime.Type_Info_Struct:
    for i in 0 ..< int(info.field_count) {
      if reflect.struct_tag_get(reflect.Struct_Tag(info.tags[i]), "json") == "-" do continue
      put(out, any{rawptr(uintptr(v.data) + info.offsets[i]), info.types[i].id})
    }
  case runtime.Type_Info_Array, runtime.Type_Info_Slice, runtime.Type_Info_Dynamic_Array:
    if !reflect.is_array(type_info_of(v.id)) do put_varint(out, u64(reflect.length(v)))
    for i in 0 ..< reflect.length(v) do put(out, reflect.index(v, i))
  case runtime.Type_Info_String:
    s, _ := reflect.as_string(v)
    put_varint(out, u64(len(s)))
    append(out, s)
  case runtime.Type_Info_Float:
    put_varint(out, u64(intrinsics.byte_swap((^u32)(v.data)^)))
  case runtime.Type_Info_Bit_Set:
    bits: u64
    mem.copy(&bits, v.data, type_info_of(v.id).size)
    put_varint(out, bits)
  case:
    i, _ := reflect.as_i64(v)
    put_varint(out, u64(i << 1 ~ i >> 63))
  }
}

@(private = "file")
put_varint :: proc(out: ^[dynamic]u8, n: u64) {
  n := n
  for ; n >= 0x80; n >>= 7 do append(out, u8(n) | 0x80)
  append(out, u8(n))
}

@(private = "file")
Reader :: struct {
  data:      []u8,
  allocator: runtime.Allocator,
  ok:        bool,
}

@(private = "file")
take :: proc(r: ^Reader, v: any) {
  #partial switch info in runtime.type_info_core(type_info_of(v.id)).variant {
  case runtime.Type_Info_Struct:
    for i in 0 ..< int(info.field_count) {
      if reflect.struct_tag_get(reflect.Struct_Tag(info.tags[i]), "json") == "-" do continue
      take(r, any{rawptr(uintptr(v.data) + info.offsets[i]), info.types[i].id})
    }
  case runtime.Type_Info_Array:
    for i in 0 ..< info.count do take(r, any{rawptr(uintptr(v.data) + uintptr(i * info.elem_size)), info.elem.id})
  case runtime.Type_Info_Slice:
    s := (^runtime.Raw_Slice)(v.data)
    s.len = take_list(r, &s.data, info.elem)
  case runtime.Type_Info_Dynamic_Array:
    d := (^runtime.Raw_Dynamic_Array)(v.data)
    d.len = take_list(r, &d.data, info.elem)
    d.cap, d.allocator = d.len, r.allocator
  case runtime.Type_Info_String:
    n := take_varint(r)
    if !r.ok || n > u64(len(r.data)) {
      r.ok = false
      return
    }
    (^string)(v.data)^ = string(slice.clone(r.data[:n], r.allocator))
    r.data = r.data[n:]
  case runtime.Type_Info_Float:
    (^u32)(v.data)^ = intrinsics.byte_swap(u32(take_varint(r)))
  case runtime.Type_Info_Bit_Set:
    bits := take_varint(r)
    mem.copy(v.data, &bits, type_info_of(v.id).size)
  case:
    n := take_varint(r)
    mem.copy(v.data, &[1]i64{i64(n >> 1) ~ -i64(n & 1)}, type_info_of(v.id).size)
  }
}

// take_list reads a length then that many elements of `elem` into a new allocation at `at`; the length.
@(private = "file")
take_list :: proc(r: ^Reader, at: ^rawptr, elem: ^runtime.Type_Info) -> int {
  n := take_varint(r)
  if !r.ok || n > u64(len(r.data)) {
    r.ok = false
    return 0
  }
  data, _ := mem.alloc(int(n) * elem.size, elem.align, r.allocator)
  at^ = data
  for i in 0 ..< int(n) do take(r, any{rawptr(uintptr(data) + uintptr(i * elem.size)), elem.id})
  return int(n)
}

@(private = "file")
take_varint :: proc(r: ^Reader) -> (n: u64) {
  for shift: uint = 0; shift < 64; shift += 7 {
    if len(r.data) == 0 {
      r.ok = false
      return 0
    }
    b := r.data[0]
    r.data = r.data[1:]
    n |= u64(b & 0x7f) << shift
    if b < 0x80 do return
  }
  r.ok = false
  return 0
}
