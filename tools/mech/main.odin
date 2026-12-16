// mech is the command line a mech authoring tool (the Blender add-on) asks what the engine makes of a design: it builds a .mech
// file into the frames and pieces the engine runs, makes the unit meshes and a joint's hardware, and checks a tool's numbers
// against the engine's. Every answer is JSON on stdout.
//
//   mech build FILE.mech        the built body: unit meshes, frames at rest, pieces, channels, legs
//   mech unit NAME PARAM [raw]  one unit mesh, sized so scaling it by a shape's size gives the shape (raw: as a piece scales it)
//   mech joint                  the hardware of a joint stack and the part girth it fits (JSON on stdin)
//   mech check FILE.mech PROBE  a tool's frame placements and curve samples against the engine's (JSON file); a pose that
//                               names a clip is the engine playing it that many seconds in
package main

import "core:encoding/json"
import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:strconv"
import "../../mjolnir/geometry"
import "../../mjolnir/mech"

Matrix :: [16]f32

Mesh :: struct {
  vertices: [][3]f32,
  normals:  [][3]f32,
  indices:  []u32,
}

BuiltUnit :: struct {
  unit:  mech.Unit,
  param: f32,
  mesh:  Mesh,
}

BuiltFrame :: struct {
  name:   string,
  parent: i32,
  kind:   mech.Kind,
  first:  i32,
  rest:   Matrix,
  turn:   [3]f32,
  lo, hi: [3]f32,
}

BuiltPiece :: struct {
  frame, unit: i32,
  local:       Matrix,
  glow:        f32,
}

BuiltChannel :: struct {
  name:         string,
  first, count: int,
}

BuiltLeg :: struct {
  chain:  []i32,
  girdle: i32,
  sole:   [3]f32,
  phase:  f32,
}

Built :: struct {
  units:    []BuiltUnit,
  frames:   []BuiltFrame,
  pieces:   []BuiltPiece,
  channels: []BuiltChannel,
  legs:     []BuiltLeg,
}

JointQuery :: struct {
  joints: []mech.PartJoint,
  girth:  f32,
}

HardwarePiece :: struct {
  unit:  string,
  place: Matrix,
}

Probe :: struct {
  poses:   []PoseProbe,
  samples: []SampleProbe,
}

PoseProbe :: struct {
  values:  []mech.Amount,
  clip:    string,
  seconds: f32,
  frames:  map[string]Matrix,
}

SampleProbe :: struct {
  clip, curve: int,
  frame, value: f32,
}

Check :: struct {
  frame_error, curve_error: f32,
  worst:                    string,
}

flat :: proc(m: mech.Mat) -> (out: Matrix) {
  for r in 0 ..< 4 do for c in 0 ..< 4 do out[r * 4 + c] = m[r, c]
  return
}

placed :: proc(out: Matrix) -> (m: mech.Mat) {
  for r in 0 ..< 4 do for c in 0 ..< 4 do m[r, c] = out[r * 4 + c]
  return
}

mesh_of :: proc(m: geometry.Mesh) -> Mesh {
  out := Mesh{vertices = make([][3]f32, len(m.vertices)), normals = make([][3]f32, len(m.vertices)), indices = m.indices}
  for v, i in m.vertices do out.vertices[i], out.normals[i] = v.position, v.normal
  return out
}

emit :: proc(v: any) -> bool {
  data, err := json.marshal(v, {use_enum_names = true})
  if err != nil do return false
  fmt.println(string(data))
  return true
}

load :: proc(path: string) -> (model: mech.Model, ok: bool) {
  data, err := os.read_entire_file(path, context.allocator)
  if err != nil do return
  return mech.model_load(data)
}

build :: proc(path: string) -> bool {
  model := load(path) or_return
  body := mech.model_build(model)
  rest := mech.body_rest(body, make([]f32, body.rig.values))
  out: Built
  out.units = make([]BuiltUnit, len(body.units))
  for u, i in body.units do out.units[i] = {u.unit, u.param, mesh_of(mech.unit_mesh(u.unit, u.param, false))}
  out.frames = make([]BuiltFrame, len(body.rig.frames))
  for f, i in body.rig.frames do out.frames[i] = {body.frame_names[i], f.parent, f.kind, f.first, flat(rest[i]), f.turn, f.lo, f.hi}
  out.pieces = make([]BuiltPiece, len(body.rig.pieces))
  for p, i in body.rig.pieces do out.pieces[i] = {p.frame, p.unit, flat(p.local), p.glow}
  out.channels = make([]BuiltChannel, len(body.channels))
  for c, i in body.channels do out.channels[i] = {c.name, c.first, c.count}
  out.legs = make([]BuiltLeg, len(body.legs))
  for l, i in body.legs {
    leg := l
    out.legs[i] = {leg.chain[:leg.count], leg.girdle, leg.sole, leg.phase}
  }
  return emit(out)
}

unit :: proc(name, param: string, raw: bool) -> bool {
  u, ok := fmt.string_to_enum_value(mech.Unit, name)
  p, _ := strconv.parse_f32(param)
  if !ok do return false
  mesh := mech.unit_mesh(u, p, false)
  size := mech.unit_scale(u, {1, 1, 1})
  if !raw do for &v in mesh.vertices do v.position *= size
  return emit(mesh_of(mesh))
}

HARDWARE := [?]string{"BOX", "CYLINDER", "SPHERE"}

joint :: proc() -> bool {
  data, err := os.read_entire_file(os.stdin, context.allocator)
  query: JointQuery
  if err != nil || json.unmarshal(data, &query) != nil do return false
  rig := mech.Rig{units = {box = 0, cylinder = 1, sphere = 2}}
  root := mech.rig_frame(&rig, -1, .FIXED)
  stack := make([]mech.Joint, len(query.joints))
  for j, i in query.joints {
    stack[i] = {kind = j.kind, size = query.girth * (j.size if j.size > 0 else 1), min = j.min, max = j.max, extend = j.extend}
  }
  mech.joint_part(&rig, {root, {rotation = 1, scale = 1}}, {{}, {0, -1, 0}, {1, 0, 0}}, stack)
  world := make([]mech.Mat, len(rig.frames))
  mech.frames_world(rig, make([]f32, rig.values), 1, world)
  out := make([]HardwarePiece, len(rig.pieces))
  for p, i in rig.pieces do out[i] = {HARDWARE[p.unit], flat(world[p.frame] * p.local)}
  return emit(out)
}

check :: proc(path, probe_path: string) -> bool {
  model := load(path) or_return
  data, err := os.read_entire_file(probe_path, context.allocator)
  probe: Probe
  if err != nil || json.unmarshal(data, &probe) != nil do return false
  body := mech.model_build(model)
  result: Check
  for pose in probe.poses {
    values := mech.stance_values(body, pose.values)
    for clip in model.clips do if clip.name == pose.clip {
      bindings := mech.clip_bind(body, clip)
      mech.clip_sample(clip, bindings, pose.seconds, values, loop = false)
    }
    world := make([]mech.Mat, len(body.rig.frames))
    mech.frames_world(body.rig, values, 1, world)
    for name, theirs in pose.frames {
      at := -1
      for n, i in body.frame_names do if n == name do at = i
      if at < 0 {
        result.worst = fmt.tprint("no frame", name)
        result.frame_error = max(result.frame_error, 1e9)
        continue
      }
      mine := flat(world[at])
      for k in 0 ..< 16 do if err := abs(mine[k] - theirs[k]); err > result.frame_error {
        result.frame_error, result.worst = err, name
      }
    }
  }
  for s in probe.samples {
    clip := model.clips[s.clip]
    result.curve_error = max(result.curve_error, abs(mech.curve_eval(clip, clip.curves[s.curve], s.frame) - s.value))
  }
  emit(result)
  return result.frame_error <= 1e-5 && result.curve_error <= 1e-5
}

main :: proc() {
  args := os.args[1:]
  ok := false
  switch {
  case len(args) == 2 && args[0] == "build":
    ok = build(args[1])
  case len(args) >= 3 && args[0] == "unit":
    ok = unit(args[1], args[2], len(args) == 4 && args[3] == "raw")
  case len(args) == 1 && args[0] == "joint":
    ok = joint()
  case len(args) == 3 && args[0] == "check":
    ok = check(args[1], args[2])
  case:
    fmt.eprintln("usage: mech build FILE | unit NAME PARAM [raw] | joint | check FILE PROBE")
  }
  os.exit(0 if ok else 1)
}
