package design

import "core:encoding/json"

// model_load reads a model from the JSON of a design file, its strings and slices made with `allocator` (an arena frees them at once).
model_load :: proc(data: []u8, allocator := context.allocator) -> (model: Model, ok: bool) {
  err := json.unmarshal(data, &model, allocator = allocator)
  return model, err == nil
}

// model_save writes `model` as the JSON of a design file.
model_save :: proc(model: Model, allocator := context.allocator) -> (data: []u8, ok: bool) {
  bytes, err := json.marshal(model, {pretty = true, use_enum_names = true, spaces = 2}, allocator)
  return bytes, err == nil
}
