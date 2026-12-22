// mech is a command line for what the engine makes of a mech file: unit meshes, the compact binary form, and a check of
// a rig's mechanics and a tool's numbers against the engine's. Every answer is JSON on stdout; what it could not make goes
// to stderr.
//
//   mech unit NAME PARAM         one unit mesh, fitting a unit box, so scaling it by a shape's size gives the shape
//   mech pack FILE.mech OUT.mechb the rig as a .mechb file, its compact binary form
//   mech nodes FILE.mech         the unit and rest position of every node of the rig
//   mech joint KIND SIZE PARENT CHILD the hardware of one joint (mechjoint): each box as cx,cy,cz,sx,sy,sz,round in its half's frame
//   mech check FILE.mech [PROBE] where the rig fails its mechanics, and a tool's piece placements and curve
//                                samples (JSON file) against the engine's
package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../mjolnir/geometry"
import "../../mjolnir/mech"
import "../../mjolnir/mechjoint"

Mesh :: struct {
  vertices: [][3]f32,
  normals:  [][3]f32,
  indices:  []u32,
}

Probe :: struct {
  poses:   []PoseProbe,
  samples: []SampleProbe,
}

// PoseProbe is the pieces a tool placed (world matrices by name, each column by column) and the points where it put the origins of
// others (a chain's end, reached however the chain bent to it), with clip `clip` `seconds` in, then `values` set, at
// scene frame `frame`; `show` asks for every piece's placement back.
PoseProbe :: struct {
  values:  []Setting,
  clip:    string,
  seconds: f32,
  frame:   f32,
  pieces:  map[string][16]f32,
  points:  map[string][3]f32,
  show:    bool,
}

Setting :: struct {
  piece: string,
  axis:  mech.Axis,
  value: f32,
}

SampleProbe :: struct {
  clip, curve:  int,
  frame, value: f32,
}

Checked :: struct {
  problems:                  []mech.Problem,
  piece_error, curve_error:  f32,
  worst:                     string,
  shown:                     [dynamic]map[string][16]f32,
}

emit :: proc(v: any) -> bool {
  data, err := json.marshal(v, {use_enum_names = true})
  if err != nil do return false
  fmt.println(string(data))
  return true
}

read :: proc(path: string) -> ([]u8, bool) {
  data, err := os.read_entire_file(path, context.allocator)
  return data, err == nil
}

unit :: proc(name, param: string) -> bool {
  u := fmt.string_to_enum_value(mechjoint.Unit, name) or_return
  p, _ := strconv.parse_f32(param)
  mesh := mechjoint.unit_mesh(u, p)
  out := Mesh{make([][3]f32, len(mesh.vertices)), make([][3]f32, len(mesh.vertices)), mesh.indices}
  for v, i in mesh.vertices do out.vertices[i], out.normals[i] = v.position, v.normal
  return emit(out)
}

pack :: proc(path, out: string) -> bool {
  rig, error, ok := mech.rig_load(read(path) or_return)
  if !ok {
    fmt.eprintln(error)
    return false
  }
  return os.write_entire_file(out, mech.rig_pack(rig)) == nil
}

Placed :: struct {
  unit:   mechjoint.Unit,
  at:     [3]f32,
}

nodes :: proc(path: string) -> bool {
  rig, error, ok := mech.rig_load(read(path) or_return)
  if !ok {
    fmt.eprintln(error)
    return false
  }
  values := mech.rig_values(rig)
  pieces := make([]mech.Mat, len(rig.pieces))
  world := make([]mech.Mat, len(rig.nodes))
  mech.pieces_world(rig, values, mech.IDENTITY, pieces)
  mech.nodes_world(rig, pieces, world)
  out := make([]Placed, len(world))
  for n, i in rig.nodes do out[i] = {n.unit, mech.mat_position(world[i])}
  return emit(out)
}

check :: proc(path, probe_path: string) -> bool {
  data := read(path) or_return
  rig, error, ok := mech.rig_load(data)
  if !ok {
    fmt.eprintln(error)
    return false
  }
  probe: Probe
  if probe_path != "" && json.unmarshal(read(probe_path) or_return, &probe) != nil do return false
  out := Checked{problems = mech.rig_check(rig)}
  world := make([]mech.Mat, len(rig.pieces))
  for pose in probe.poses {
    values := mech.rig_values(rig)
    for clip in rig.clips do if clip.name == pose.clip do mech.clip_sample(clip, pose.seconds, values, loop = false)
    for s in pose.values {
      if slot, found := mech.piece_slot(rig, s.piece, s.axis); found do values[slot] = s.value
    }
    mech.rig_drive(rig, values, pose.frame)
    mech.rig_solve(rig, values, mech.IDENTITY)
    mech.pieces_world(rig, values, mech.IDENTITY, world)
    if pose.show {
      placed := make(map[string][16]f32, len(rig.pieces))
      for p, i in rig.pieces do placed[p.name] = transmute([16]f32)world[i]
      append(&out.shown, placed)
    }
    for name, theirs in pose.pieces {
      at, found := mech.piece_find(rig, name)
      if !found {
        out.piece_error, out.worst = max(f32), name
        continue
      }
      for row in 0 ..< 4 do for column in 0 ..< 4 do if e := abs(world[at][row, column] - theirs[column * 4 + row]); e > out.piece_error do out.piece_error, out.worst = e, name
    }
    for name, theirs in pose.points {
      at, found := mech.piece_find(rig, name)
      if !found {
        out.piece_error, out.worst = max(f32), name
        continue
      }
      if e := linalg.distance(mech.mat_position(world[at]), theirs); e > out.piece_error do out.piece_error, out.worst = e, name
    }
  }
  for s in probe.samples {
    clip := rig.clips[s.clip]
    out.curve_error = max(out.curve_error, abs(mech.curve_eval(clip, clip.curves[s.curve], s.frame) - s.value))
  }
  emit(out)
  return out.piece_error <= 1e-5 && out.curve_error <= 1e-5
}

warn :: proc(_: rawptr, _: log.Level, text: string, _: log.Options, _ := #caller_location) {
  fmt.eprintln(text)
}

Shaped :: struct {
  unit:  mechjoint.Unit,
  child: bool,
  local: [16]f32,
}

box_of :: proc(text: string) -> (box: mechjoint.Box, ok: bool) {
  fields := strings.split(text, ",", context.temp_allocator)
  if len(fields) != 7 do return
  for i in 0 ..< 3 {
    box.centre[i] = strconv.parse_f32(fields[i]) or_return
    box.size[i] = strconv.parse_f32(fields[3 + i]) or_return
  }
  box.round = fields[6] == "1"
  return box, true
}

joint :: proc(kind, size, parent, child: string) -> bool {
  k := fmt.string_to_enum_value(mechjoint.Kind, kind) or_return
  s := fmt.string_to_enum_value(mechjoint.Size, size) or_return
  shapes := make([dynamic]mechjoint.Shape)
  mechjoint.joint_make(k, s, box_of(parent) or_return, box_of(child) or_return, &shapes)
  out := make([]Shaped, len(shapes))
  for shape, i in shapes {
    out[i] = {shape.unit, shape.child, {}}
    for r in 0 ..< 4 do for c in 0 ..< 4 do out[i].local[4 * r + c] = shape.local[r, c]
  }
  return emit(out)
}

main :: proc() {
  context.logger = {warn, nil, .Warning, {}}
  args := os.args[1:]
  ok := false
  switch {
  case len(args) == 3 && args[0] == "unit":
    ok = unit(args[1], args[2])
  case len(args) == 3 && args[0] == "pack":
    ok = pack(args[1], args[2])
  case len(args) == 2 && args[0] == "nodes":
    ok = nodes(args[1])
  case len(args) == 5 && args[0] == "joint":
    ok = joint(args[1], args[2], args[3], args[4])
  case len(args) >= 2 && args[0] == "check":
    ok = check(args[1], args[2] if len(args) == 3 else "")
  case:
    fmt.eprintln("usage: mech unit NAME PARAM | pack FILE OUT | nodes FILE | joint KIND SIZE PARENT CHILD | check FILE [PROBE]")
  }
  os.exit(0 if ok else 1)
}
