package geometry

import "core:math"
import "core:math/linalg"

// A Recipe describes a procedural model as data: a contiguous array of nodes, each one operation
// on meshes made by earlier nodes (named by index), the last node being the model. One seed
// drives every random choice, so a recipe and a seed always build the same mesh.
//
//   op         inputs   reads
//   LATHE      -        points (height, radius) bottom to top, count sides, values.x flat, values.y > 0 faceted
//   EXTRUDE    -        points outline in XY, values.x depth (along Z)
//   SWEEP      -        points path in XY, count section sides, values.xy radius at its start and end
//   SPHERE     -        count segments
//   TORUS      -        count segments, values.x the tube's radius (the ring's is 1), in the XY plane around Z
//   BOX        -        (a 1x1x1 cube)
//   MODEL      -        count: which of the models passed to recipe_build
//   TRANSFORM  1        position, rotation (degrees, XYZ), scale
//   TAPER      1        axis, points curve (place along 0..1, scale)
//   TWIST      1        axis, values.x degrees
//   BEND       1        axis, values.x degrees
//   DISPLACE   1        values.x amplitude, values.y frequency
//   JITTER     1        axis, values.x amount
//   FACET      1
//   SMOOTH     1
//   MERGE      1..8
//   MIRROR     1        axis
//   ARRAY      1        count, position/rotation/scale the step, values.x > 0 rigs each copy on its joint
//   BIND       1        count: the joint
//   PAINT      1        color, axis, values.xy the range along it (from, to; to 0: the end)
RecipeOp :: enum u8 {
  LATHE,
  EXTRUDE,
  SWEEP,
  SPHERE,
  TORUS,
  BOX,
  MODEL,
  TRANSFORM,
  TAPER,
  TWIST,
  BEND,
  DISPLACE,
  JITTER,
  FACET,
  SMOOTH,
  MERGE,
  MIRROR,
  ARRAY,
  BIND,
  PAINT,
}

// RECIPE_OP_NAME: each op's name as written in data.
RECIPE_OP_NAME := [RecipeOp]string {
  .LATHE     = "lathe",
  .EXTRUDE   = "extrude",
  .SWEEP     = "sweep",
  .SPHERE    = "sphere",
  .TORUS     = "torus",
  .BOX       = "box",
  .MODEL     = "model",
  .TRANSFORM = "transform",
  .TAPER     = "taper",
  .TWIST     = "twist",
  .BEND      = "bend",
  .DISPLACE  = "displace",
  .JITTER    = "jitter",
  .FACET     = "facet",
  .SMOOTH    = "smooth",
  .MERGE     = "merge",
  .MIRROR    = "mirror",
  .ARRAY     = "array",
  .BIND      = "bind",
  .PAINT     = "paint",
}

// AXIS_NAME: each axis's name as written in data.
AXIS_NAME := [Axis]string {
  .X = "x",
  .Y = "y",
  .Z = "z",
}

// RecipeNode is one operation of a recipe; which fields it reads depends on its op (see Recipe).
// `inputs` are indices of earlier nodes.
RecipeNode :: struct {
  op:       RecipeOp,
  inputs:   []i32,
  points:   [][2]f32,
  count:    int,
  axis:     Axis,
  values:   [4]f32,
  position: [3]f32,
  rotation: [3]f32,
  scale:    [3]f32,
  color:    [4]f32,
}

Recipe :: struct {
  seed:  u32,
  nodes: []RecipeNode,
}

// RECIPE_INPUTS: how many inputs each op takes, at least and at most.
RECIPE_INPUTS := [RecipeOp][2]int {
  .LATHE     = {0, 0},
  .EXTRUDE   = {0, 0},
  .SWEEP     = {0, 0},
  .SPHERE    = {0, 0},
  .TORUS     = {0, 0},
  .BOX       = {0, 0},
  .MODEL     = {0, 0},
  .TRANSFORM = {1, 1},
  .TAPER     = {1, 1},
  .TWIST     = {1, 1},
  .BEND      = {1, 1},
  .DISPLACE  = {1, 1},
  .JITTER    = {1, 1},
  .FACET     = {1, 1},
  .SMOOTH    = {1, 1},
  .MERGE     = {1, 8},
  .MIRROR    = {1, 1},
  .ARRAY     = {1, 1},
  .BIND      = {1, 1},
  .PAINT     = {1, 1},
}

// RecipeError says what is wrong with a recipe and at which node.
RecipeError :: struct {
  node:    int,
  message: string,
}

// recipe_check finds the first fault of a recipe: no nodes, an input that is not an earlier
// node, too few or too many inputs, a model it was not given.
recipe_check :: proc(recipe: Recipe, models: int) -> (RecipeError, bool) {
  if len(recipe.nodes) == 0 do return {-1, "no nodes"}, false
  for n, i in recipe.nodes {
    for k in n.inputs do if k < 0 || int(k) >= i do return {i, "an input is not an earlier node"}, false
    want := RECIPE_INPUTS[n.op]
    if len(n.inputs) < want[0] || len(n.inputs) > want[1] do return {i, "wrong number of inputs"}, false
    if n.op == .MODEL && (n.count < 0 || n.count >= models) do return {i, "no such model"}, false
  }
  return {}, true
}

// recipe_build builds a recipe's model (its last node), with `models` the meshes MODEL nodes
// name (loaded from files by the caller). The intermediate meshes are freed; a recipe that fails
// recipe_check builds nothing.
recipe_build :: proc(recipe: Recipe, models: []Mesh = nil) -> (mesh: Mesh, ok: bool) {
  recipe_check(recipe, len(models)) or_return
  built := make([]Mesh, len(recipe.nodes), context.temp_allocator)
  defer for m, i in built do if i < len(built) - 1 do mesh_destroy(m)
  for n, i in recipe.nodes {
    seed := hash_u32(recipe.seed ~ hash_u32(u32(i)))
    built[i] = RECIPE_BUILDERS[n.op](n, built, models, seed)
  }
  return built[len(built) - 1], true
}

@(private = "file")
Builder :: proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh

@(private = "file")
first :: proc(n: RecipeNode, built: []Mesh) -> Mesh {
  return built[n.inputs[0]]
}

@(private = "file")
placement :: proc(n: RecipeNode) -> Transform {
  r := linalg.to_radians(n.rotation)
  return {
    position = n.position,
    rotation = linalg.quaternion_from_euler_angles_f32(r.x, r.y, r.z, .XYZ),
    scale = n.scale if n.scale != {} else {1, 1, 1},
  }
}

@(private = "file")
RECIPE_BUILDERS := [RecipeOp]Builder {
  .LATHE = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return make_profile_lathe(n.points, u32(max(n.count, 3)), n.values.x, n.values.y > 0)
  },
  .EXTRUDE = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return make_extrusion(n.points, n.values.x if n.values.x > 0 else 0.1)
  },
  .SWEEP = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    sides := max(n.count, 3)
    section := make([][2]f32, sides, context.temp_allocator)
    for &q, k in section do q = {math.cos(math.TAU * f32(k) / f32(sides)), math.sin(math.TAU * f32(k) / f32(sides))}
    path := make([][3]f32, len(n.points), context.temp_allocator)
    for &p, k in path do p = {n.points[k].x, n.points[k].y, 0}
    return make_sweep(section, path, n.values.xy)
  },
  .SPHERE = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    s := u32(max(n.count, 4))
    return make_sphere(s, max(s / 2, 2), 0.5)
  },
  .TORUS = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return make_torus(u32(max(n.count, 4)), 12, 1, n.values.x if n.values.x > 0 else 0.25)
  },
  .BOX = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    box := make_cube()
    mesh_transform(box, {rotation = linalg.QUATERNIONF32_IDENTITY, scale = {0.5, 0.5, 0.5}})
    return box
  },
  .MODEL = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_clone(models[n.count])
  },
  .TRANSFORM = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    out := mesh_clone(first(n, built))
    mesh_transform(out, placement(n))
    return out
  },
  .TAPER = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_taper(first(n, built), n.axis, n.points)
  },
  .TWIST = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_twist(first(n, built), n.axis, n.values.x)
  },
  .BEND = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_bend(first(n, built), n.axis, n.values.x)
  },
  .DISPLACE = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_displace(first(n, built), n.values.x, n.values.y, seed)
  },
  .JITTER = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_jitter(first(n, built), n.axis, n.values.x, seed)
  },
  .FACET = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_facet(first(n, built))
  },
  .SMOOTH = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_smooth(first(n, built))
  },
  .MERGE = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    parts := make([dynamic]Mesh, context.temp_allocator)
    places := make([dynamic]Transform, context.temp_allocator)
    for k in n.inputs {
      append(&parts, built[k])
      append(&places, TRANSFORM_IDENTITY)
    }
    return mesh_merge(parts[:], places[:])
  },
  .MIRROR = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_mirror(first(n, built), n.axis)
  },
  .ARRAY = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_array(first(n, built), n.count, placement(n), n.values.x > 0)
  },
  .BIND = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_bind(first(n, built), u32(max(n.count, 0)))
  },
  .PAINT = proc(n: RecipeNode, built: []Mesh, models: []Mesh, seed: u32) -> Mesh {
    return mesh_paint(first(n, built), n.color, n.axis, n.values.x, n.values.y if n.values.y > 0 else 1)
  },
}
