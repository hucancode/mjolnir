// mech is the command line a mech authoring tool (the Blender add-on) asks what the engine makes of a rig: it bakes a
// design into the flat rig, makes unit meshes and joints, and checks a rig's look and a tool's numbers against the
// engine's. Every answer is JSON on stdout; what it could not make goes to stderr.
//
//   mech bake DESIGN.json        the flat rig (.mech) a design builds into
//   mech dress DESIGN.json       the same with the hardware every sized joint of the design fits
//   mech unit NAME PARAM [raw]   one unit mesh, sized so scaling it by a shape's size gives the shape (raw: as a node scales it)
//   mech joint                   a joint (JointSpec as JSON on stdin) as a rig whose bone 0 is what holds it, and where
//                                its look fails its stops
//   mech check FILE.mech [PROBE] where the rig's nodes fail its channels, and a tool's bone placements and curve
//                                samples (JSON file) against the engine's
package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../mjolnir/geometry"
import "../../mjolnir/mech"
import "design"

Matrix :: [16]f32

Mesh :: struct {
  vertices: [][3]f32,
  normals:  [][3]f32,
  indices:  []u32,
}

JointSpec :: struct {
  joint:  design.PartJoint,
  socket: geometry.Face,
  look:   design.Hardware,
}

// Joint is a joint made by `mech joint` and the problems its look has over its stops.
Joint :: struct {
  rig:      mech.Rig,
  problems: []Problem,
}

Probe :: struct {
  poses:   []PoseProbe,
  samples: []SampleProbe,
}

// PoseProbe is the bones a tool placed (world matrices by name) with clip `clip` `seconds` in, then `values` set, at
// scene frame `frame`.
PoseProbe :: struct {
  values:  []Setting,
  clip:    string,
  seconds: f32,
  frame:   f32,
  bones:   map[string]Matrix,
}

Setting :: struct {
  bone:  string,
  axis:  mech.Axis,
  value: f32,
}

SampleProbe :: struct {
  clip, curve:  int,
  frame, value: f32,
}

Checked :: struct {
  problems:                 []Problem,
  bone_error, curve_error:  f32,
  worst:                    string,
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

bake :: proc(path: string, dressed: bool) -> bool {
  model, ok := design.model_load(read(path) or_return)
  if !ok do return false
  body := design.build(design.dress(model) if dressed else model)
  data := mech.rig_save(body.rig) or_return
  fmt.print(string(data))
  return true
}

unit :: proc(name, param: string, raw: bool) -> bool {
  u := fmt.string_to_enum_value(mech.Unit, name) or_return
  p, _ := strconv.parse_f32(param)
  mesh := mech.unit_mesh(u, p, false)
  size := mech.unit_scale(u, {1, 1, 1})
  out := Mesh{make([][3]f32, len(mesh.vertices)), make([][3]f32, len(mesh.vertices)), mesh.indices}
  for v, i in mesh.vertices do out.vertices[i], out.normals[i] = v.position * (1 if raw else size), v.normal
  return emit(out)
}

joint :: proc() -> bool {
  data, err := os.read_entire_file(os.stdin, context.allocator)
  spec: JointSpec
  if err != nil || json.unmarshal(data, &spec) != nil do return false
  body := design.joint_rig(spec.joint, spec.socket, spec.look)
  return emit(Joint{body.rig, rig_check(body.rig)})
}

check :: proc(path, probe_path: string) -> bool {
  rig, error, ok := mech.rig_load(read(path) or_return)
  if !ok {
    fmt.eprintln(error)
    return false
  }
  probe: Probe
  if probe_path != "" && json.unmarshal(read(probe_path) or_return, &probe) != nil do return false
  out := Checked{problems = rig_check(rig)}
  world := make([]mech.Mat, len(rig.bones))
  for pose in probe.poses {
    values := mech.rig_values(rig)
    for clip in rig.clips do if clip.name == pose.clip do mech.clip_sample(clip, mech.clip_bind(rig, clip), pose.seconds, values, loop = false)
    for s in pose.values {
      bone, _ := mech.bone_find(rig, s.bone)
      if c, found := mech.channel_find(rig, bone, s.axis); found do values[c] = s.value
    }
    mech.rig_drive(rig, values, pose.frame)
    mech.bones_world(rig, values, mech.IDENTITY, world)
    for name, theirs in pose.bones {
      at, found := mech.bone_find(rig, name)
      if !found {
        out.bone_error, out.worst = max(f32), name
        continue
      }
      mine := transmute(Matrix)world[at]
      for k in 0 ..< 16 do if e := abs(mine[k] - theirs[k]); e > out.bone_error do out.bone_error, out.worst = e, name
    }
  }
  for s in probe.samples {
    clip := rig.clips[s.clip]
    out.curve_error = max(out.curve_error, abs(mech.curve_eval(clip, clip.curves[s.curve], s.frame) - s.value))
  }
  emit(out)
  return out.bone_error <= 1e-5 && out.curve_error <= 1e-5
}

warn :: proc(_: rawptr, _: log.Level, text: string, _: log.Options, _ := #caller_location) {
  fmt.eprintln(text)
}

main :: proc() {
  context.logger = {warn, nil, .Warning, {}}
  args := os.args[1:]
  ok := false
  switch {
  case len(args) == 2 && args[0] == "bake":
    ok = bake(args[1], false)
  case len(args) == 2 && args[0] == "dress":
    ok = bake(args[1], true)
  case len(args) >= 3 && args[0] == "unit":
    ok = unit(args[1], args[2], len(args) == 4 && args[3] == "raw")
  case len(args) == 1 && args[0] == "joint":
    ok = joint()
  case len(args) >= 2 && args[0] == "check":
    ok = check(args[1], args[2] if len(args) == 3 else "")
  case:
    fmt.eprintln("usage: mech bake DESIGN | dress DESIGN | unit NAME PARAM [raw] | joint | check FILE [PROBE]")
  }
  os.exit(0 if ok else 1)
}
