package geometry

import "core:math"
import "core:math/noise"
import "core:math/linalg"
import "core:slice"

// Mesh operations for procedural models. Each returns a new mesh and leaves its input as it was,
// so one built piece can feed several others (recipe.odin chains them from data).

// Axis names one of the three coordinate axes.
Axis :: enum u8 {
  X,
  Y,
  Z,
}

// counter_clockwise returns polygon wound counter-clockwise (seen from +Z), reversed into the
// temp allocator when it was clockwise.
counter_clockwise :: proc(polygon: [][2]f32) -> [][2]f32 {
  if polygon_area(polygon) >= 0 do return polygon
  reversed := slice.clone(polygon, context.temp_allocator)
  slice.reverse(reversed)
  return reversed
}

// polygon_area is the signed area of a polygon: positive when it winds counter-clockwise.
polygon_area :: proc(polygon: [][2]f32) -> f32 {
  sum: f32
  for a, i in polygon {
    b := polygon[(i + 1) % len(polygon)]
    sum += a.x * b.y - b.x * a.y
  }
  return sum / 2
}

// triangulate_polygon cuts a simple counter-clockwise polygon into triangles (ear clipping),
// returned as indices into it, each triangle counter-clockwise.
triangulate_polygon :: proc(polygon: [][2]f32, allocator := context.allocator) -> []u32 {
  n := len(polygon)
  out := make([dynamic]u32, 0, 3 * max(n - 2, 0), allocator)
  left := make([dynamic]u32, 0, n, context.temp_allocator)
  for i in 0 ..< n do append(&left, u32(i))
  turn :: proc(a, b, c: [2]f32) -> f32 {
    return linalg.cross(b - a, c - b)
  }
  inside :: proc(p, a, b, c: [2]f32) -> bool {
    return turn(a, b, p) >= 0 && turn(b, c, p) >= 0 && turn(c, a, p) >= 0
  }
  for guard := 0; len(left) > 3 && guard < n * n; guard += 1 {
    m := len(left)
    clipped := false
    for k in 0 ..< m {
      ia, ib, ic := left[k], left[(k + 1) % m], left[(k + 2) % m]
      a, b, c := polygon[ia], polygon[ib], polygon[ic]
      if turn(a, b, c) <= 1e-9 do continue
      ear := true
      for j in left do if j != ia && j != ib && j != ic && inside(polygon[j], a, b, c) {
        ear = false
        break
      }
      if !ear do continue
      append(&out, ia, ib, ic)
      ordered_remove(&left, (k + 1) % m)
      clipped = true
      break
    }
    // a degenerate polygon: fan the rest
    if !clipped do break
  }
  for k in 1 ..< len(left) - 1 do append(&out, left[0], left[k], left[k + 1])
  return out[:]
}

// make_profile_lathe turns a profile of (height, radius) points, bottom to top, about the Y axis
// with `sides` columns, closing the ends that stand off the axis. `flat` squashes it along Z
// (0 round, 1 flat), as a blade from a spindle; a faceted one shades each quad flat.
make_profile_lathe :: proc(
  profile: [][2]f32,
  sides: u32 = 16,
  flat: f32 = 0,
  faceted := false,
  color: [4]f32 = {1, 1, 1, 1},
) -> Mesh {
  n := len(profile)
  if n < 2 do return {}
  // make_lathe walks down the outside: top to bottom
  side := make([]ProfilePoint, n, context.temp_allocator)
  for k in 0 ..< n {
    p := profile[n - 1 - k]
    up, down := profile[min(n - 1 - k + 1, n - 1)], profile[max(n - 1 - k - 1, 0)]
    d := [2]f32{down.y - up.y, down.x - up.x} // (radius, height) going down
    side[k] = {position = {p.y, p.x}, normal = linalg.normalize0([2]f32{-d.y, d.x}), v = f32(k) / f32(n - 1)}
  }
  strips := make([dynamic][]ProfilePoint, context.temp_allocator)
  append(&strips, side)
  top, bottom := profile[n - 1], profile[0]
  if top.y > 1e-6 {
    cap := make([]ProfilePoint, 2, context.temp_allocator)
    cap[0], cap[1] = {position = {0, top.x}, normal = {0, 1}}, {position = {top.y, top.x}, normal = {0, 1}}
    append(&strips, cap)
  }
  if bottom.y > 1e-6 {
    cap := make([]ProfilePoint, 2, context.temp_allocator)
    cap[0], cap[1] = {position = {bottom.y, bottom.x}, normal = {0, -1}}, {position = {0, bottom.x}, normal = {0, -1}}
    append(&strips, cap)
  }
  mesh := make_lathe(strips[:], max(sides, 3), color = color, faceted = faceted)
  mesh_transform(mesh, {rotation = linalg.QUATERNIONF32_IDENTITY, scale = {1, 1, max(1 - flat, 0.01)}})
  return mesh
}

// make_sweep runs a `section` polygon (counter-clockwise, about its origin) along `path`, its
// size easing from radius[0] at the first point to radius[1] at the last, and caps both ends.
// The section turns with the path (parallel transport), never twisting about it.
make_sweep :: proc(section: [][2]f32, path: [][3]f32, radius: [2]f32 = {1, 1}, color: [4]f32 = {1, 1, 1, 1}) -> Mesh {
  s, p := len(section), len(path)
  if s < 3 || p < 2 do return {}
  shape := counter_clockwise(section)
  caps := triangulate_polygon(shape, context.temp_allocator)
  vertices := make([]Vertex, p * (s + 1) + 2 * s)
  indices := make([]u32, (p - 1) * s * 6 + 2 * len(caps))
  tangent := linalg.normalize0(path[1] - path[0])
  normal, _ := tangent_basis(tangent)
  normal = linalg.normalize0(normal)
  frames := make([][3][3]f32, p, context.temp_allocator) // right, up, tangent per ring
  for k in 0 ..< p {
    next := linalg.normalize0(path[min(k + 1, p - 1)] - path[max(k - 1, 0)])
    // transport the frame: turn it by the rotation taking the last tangent onto this one
    turn := linalg.quaternion_between_two_vector3(tangent, next) if linalg.length(next - tangent) > 1e-6 else linalg.QUATERNIONF32_IDENTITY
    normal = linalg.mul(turn, normal)
    tangent = next
    frames[k] = {linalg.cross(normal, tangent), normal, tangent}
  }
  v := 0
  for k in 0 ..< p {
    r := math.lerp(radius[0], radius[1], f32(k) / f32(p - 1))
    f := frames[k]
    for j in 0 ..= s {
      q := shape[j % s]
      prev, next := shape[(j + s - 1) % s], shape[(j + 1) % s]
      out := linalg.normalize0([2]f32{next.y - prev.y, prev.x - next.x})
      vertices[v] = {
        position = path[k] + r * (q.x * f[0] + q.y * f[1]),
        normal   = linalg.normalize0(out.x * f[0] + out.y * f[1]),
        color    = color,
        uv       = {f32(j) / f32(s), f32(k) / f32(p - 1)},
      }
      v += 1
    }
  }
  i := 0
  for k in 0 ..< p - 1 do for j in 0 ..< s {
    a := u32(k * (s + 1) + j)
    b := a + u32(s + 1)
    q := indices[i:]
    q[0], q[1], q[2], q[3], q[4], q[5] = a, b, a + 1, a + 1, b, b + 1
    i += 6
  }
  for end in 0 ..< 2 {
    k := end * (p - 1)
    base := u32(v)
    f := frames[k]
    r := radius[end]
    facing := f[2] if end == 1 else -f[2]
    for q in shape {
      vertices[v] = {position = path[k] + r * (q.x * f[0] + q.y * f[1]), normal = facing, color = color, uv = q * 0.5 + 0.5}
      v += 1
    }
    for t := 0; t + 2 < len(caps); t += 3 {
      a, b, c := base + caps[t], base + caps[t + 1], base + caps[t + 2]
      q := indices[i:]
      if end == 1 do q[0], q[1], q[2] = a, b, c
      else do q[0], q[1], q[2] = a, c, b
      i += 3
    }
  }
  return make_mesh(vertices, indices)
}

// mesh_clone copies a mesh.
mesh_clone :: proc(mesh: Mesh) -> Mesh {
  return {vertices = slice.clone(mesh.vertices), skinnings = slice.clone(mesh.skinnings), indices = slice.clone(mesh.indices)}
}

// mesh_extent is the lowest and highest coordinate of a mesh's vertices along axis.
mesh_extent :: proc(mesh: Mesh, axis: Axis) -> (lo, hi: f32) {
  if len(mesh.vertices) == 0 do return
  lo, hi = math.F32_MAX, -math.F32_MAX
  for v in mesh.vertices do lo, hi = min(lo, v.position[axis]), max(hi, v.position[axis])
  return
}

// mesh_renormal recomputes a mesh's normals from its triangles, each vertex the area-weighted
// sum of the faces using it (vertices split at a hard edge stay hard), and its tangents.
mesh_renormal :: proc(mesh: Mesh) {
  for &v in mesh.vertices do v.normal, v.tangent = {}, {}
  for t := 0; t + 2 < len(mesh.indices); t += 3 {
    a, b, c := mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]
    face := linalg.cross(mesh.vertices[b].position - mesh.vertices[a].position, mesh.vertices[c].position - mesh.vertices[a].position)
    for k in ([3]u32{a, b, c}) do mesh.vertices[k].normal += face
  }
  for &v in mesh.vertices do v.normal = linalg.normalize0(v.normal)
  make_mesh(mesh.vertices, mesh.indices, mesh.skinnings)
}

// mesh_array lays out `count` copies of a mesh, copy k placed by `step` applied k times (copy 0
// as it is): a row, a ring or a spiral of pieces. When `rig` each copy rides its own joint k, a
// chain of rigid links (the bones from mesh_joint_pivots).
mesh_array :: proc(mesh: Mesh, count: int, step: Transform, rig := false) -> Mesh {
  n := max(count, 1)
  parts := make([]Mesh, n, context.temp_allocator)
  places := make([]Transform, n, context.temp_allocator)
  place := TRANSFORM_IDENTITY
  for k in 0 ..< n {
    parts[k] = mesh if !rig else mesh_bind(mesh, u32(k), context.temp_allocator)
    places[k] = place
    place = transform_mul(place, step)
  }
  return mesh_merge(parts, places)
}

// mesh_mirror adds to a mesh its mirror image across the plane through the origin normal to axis.
mesh_mirror :: proc(mesh: Mesh, axis: Axis) -> Mesh {
  flip := [3]f32{1, 1, 1}
  flip[axis] = -1
  parts := [2]Mesh{mesh, mesh}
  places := [2]Transform{TRANSFORM_IDENTITY, {rotation = linalg.QUATERNIONF32_IDENTITY, scale = flip}}
  return mesh_merge(parts[:], places[:])
}

// curve_at reads a curve of (x, y) points sorted by x at x, linear between them and flat past
// its ends; an empty curve is 1 everywhere.
curve_at :: proc(curve: [][2]f32, x: f32) -> f32 {
  if len(curve) == 0 do return 1
  if x <= curve[0].x do return curve[0].y
  for k in 1 ..< len(curve) do if x <= curve[k].x {
    a, b := curve[k - 1], curve[k]
    return math.lerp(a.y, b.y, (x - a.x) / max(b.x - a.x, 1e-6))
  }
  return curve[len(curve) - 1].y
}

@(private = "file")
across :: proc(axis: Axis) -> (Axis, Axis) {
  return Axis((int(axis) + 1) % 3), Axis((int(axis) + 2) % 3)
}

// mesh_taper scales a mesh across axis by `curve` read at each vertex's place along it (0 at the
// low end, 1 at the high one): a spear's point, a tail thinning out.
mesh_taper :: proc(mesh: Mesh, axis: Axis, curve: [][2]f32) -> Mesh {
  out := mesh_clone(mesh)
  lo, hi := mesh_extent(mesh, axis)
  u, w := across(axis)
  for &v in out.vertices {
    s := curve_at(curve, (v.position[axis] - lo) / max(hi - lo, 1e-6))
    v.position[u] *= s
    v.position[w] *= s
  }
  mesh_renormal(out)
  return out
}

// mesh_twist turns a mesh about axis, more along it: 0 at the low end, `degrees` at the high one.
mesh_twist :: proc(mesh: Mesh, axis: Axis, degrees: f32) -> Mesh {
  out := mesh_clone(mesh)
  lo, hi := mesh_extent(mesh, axis)
  u, w := across(axis)
  for &v in out.vertices {
    a := math.to_radians(degrees) * (v.position[axis] - lo) / max(hi - lo, 1e-6)
    x, y := v.position[u], v.position[w]
    v.position[u], v.position[w] = x * math.cos(a) - y * math.sin(a), x * math.sin(a) + y * math.cos(a)
  }
  mesh_renormal(out)
  return out
}

// mesh_bend curls a mesh along axis into an arc of `degrees`, toward the next axis (Y bends
// toward Z, Z toward X, X toward Y), its low end staying put.
mesh_bend :: proc(mesh: Mesh, axis: Axis, degrees: f32) -> Mesh {
  out := mesh_clone(mesh)
  theta := math.to_radians(degrees)
  if abs(theta) < 1e-5 do return out
  lo, hi := mesh_extent(mesh, axis)
  toward, _ := across(axis)
  radius := (hi - lo) / theta
  for &v in out.vertices {
    a := theta * (v.position[axis] - lo) / max(hi - lo, 1e-6)
    r := radius - v.position[toward]
    v.position[axis] = lo + r * math.sin(a)
    v.position[toward] = radius - r * math.cos(a)
  }
  mesh_renormal(out)
  return out
}

// mesh_displace pushes each vertex along its normal by `amplitude` times noise at
// `frequency` times its position (three octaves of simplex noise): rock, embers, a rough edge.
mesh_displace :: proc(mesh: Mesh, amplitude, frequency: f32, seed: u32 = 0) -> Mesh {
  out := mesh_clone(mesh)
  for &v in out.vertices {
    sum, weight: f32
    for octave in 0 ..< 3 {
      scale := f32(int(1) << uint(octave))
      sum += f32(noise.noise_3d_improve_xz(i64(seed), [3]f64{f64(v.position.x), f64(v.position.y), f64(v.position.z)} * f64(frequency * scale))) / scale
      weight += 1 / scale
    }
    v.position += v.normal * amplitude * sum / weight
  }
  mesh_renormal(out)
  return out
}

// mesh_jitter scales each cross-section of a mesh (the vertices at one place along axis) across
// axis by a random factor in 1 ± amount: a stick of uneven segments from an even one.
mesh_jitter :: proc(mesh: Mesh, axis: Axis, amount: f32, seed: u32 = 0) -> Mesh {
  out := mesh_clone(mesh)
  u, w := across(axis)
  for &v in out.vertices {
    s := 1 + amount * (2 * random01(seed, u32(quantize_float(v.position, 1e4)[axis])) - 1)
    v.position[u] *= s
    v.position[w] *= s
  }
  mesh_renormal(out)
  return out
}

// mesh_facet gives each triangle its own three vertices with its face normal: hard, cut-gem
// shading.
mesh_facet :: proc(mesh: Mesh) -> Mesh {
  n := len(mesh.indices)
  vertices := make([]Vertex, n)
  skinnings := make([]SkinningData, n if len(mesh.skinnings) > 0 else 0)
  indices := make([]u32, n)
  for index, k in mesh.indices {
    vertices[k] = mesh.vertices[index]
    if len(skinnings) > 0 do skinnings[k] = mesh.skinnings[index]
    indices[k] = u32(k)
  }
  out := Mesh{vertices = vertices, skinnings = skinnings, indices = indices}
  mesh_renormal(out)
  return out
}

// mesh_smooth gives every vertex the normal averaged over all faces meeting at its position,
// joining hard edges.
mesh_smooth :: proc(mesh: Mesh) -> Mesh {
  out := mesh_clone(mesh)
  mesh_renormal(out)
  sums := make(map[[3]i32][3]f32, len(out.vertices), context.temp_allocator)
  for v in out.vertices do sums[quantize_float(v.position, 1e4)] += v.normal
  for &v in out.vertices do v.normal = linalg.normalize0(sums[quantize_float(v.position, 1e4)])
  return out
}

// mesh_bind puts a whole mesh on one joint, rigidly.
mesh_bind :: proc(mesh: Mesh, joint: u32, allocator := context.allocator) -> Mesh {
  out := Mesh {
    vertices  = slice.clone(mesh.vertices, allocator),
    skinnings = make([]SkinningData, len(mesh.vertices), allocator),
    indices   = slice.clone(mesh.indices, allocator),
  }
  for &s in out.skinnings do s = {joints = {joint, 0, 0, 0}, weights = {1, 0, 0, 0}}
  return out
}

// mesh_paint sets the color of the vertices whose place along axis (0 at the low end, 1 at the
// high one) is within [from, to]: a glowing blade on a plain hilt.
mesh_paint :: proc(mesh: Mesh, color: [4]f32, axis: Axis = .Y, from: f32 = 0, to: f32 = 1) -> Mesh {
  out := mesh_clone(mesh)
  lo, hi := mesh_extent(mesh, axis)
  for &v in out.vertices {
    t := (v.position[axis] - lo) / max(hi - lo, 1e-6)
    if t >= from - 1e-5 && t <= to + 1e-5 do v.color = color
  }
  return out
}

// mesh_normalise centres a mesh's bounds on the origin and scales it uniformly so its longest
// side is 1.
mesh_normalise :: proc(mesh: Mesh) -> Mesh {
  out := mesh_clone(mesh)
  if len(out.vertices) == 0 do return out
  lo, hi: [3]f32
  for axis in Axis do lo[axis], hi[axis] = mesh_extent(out, axis)
  size, centre := hi - lo, (hi + lo) / 2
  s := 1 / max(size.x, size.y, size.z, 1e-6)
  mesh_transform(out, {position = -centre * s, rotation = linalg.QUATERNIONF32_IDENTITY, scale = {s, s, s}})
  return out
}

// mesh_joint_count is one past the highest joint a skinned mesh's vertices ride (0 unskinned).
mesh_joint_count :: proc(mesh: Mesh) -> int {
  n := 0
  for s in mesh.skinnings do for j, k in s.joints do if s.weights[k] > 0 do n = max(n, int(j) + 1)
  return n
}

// mesh_joint_pivots are the points a chain of rigid links (mesh_array with rig) turns about,
// read from where its links lie: joint 0 turns at the start of the first link, joint k halfway
// between links k - 1 and k.
mesh_joint_pivots :: proc(mesh: Mesh, allocator := context.allocator) -> [][3]f32 {
  n := mesh_joint_count(mesh)
  centres := make([][3]f32, n, context.temp_allocator)
  counts := make([]f32, n, context.temp_allocator)
  for s, i in mesh.skinnings {
    j := s.joints[0]
    centres[j] += mesh.vertices[i].position
    counts[j] += 1
  }
  for &c, j in centres do c /= max(counts[j], 1)
  pivots := make([][3]f32, n, allocator)
  for j in 0 ..< n {
    pivots[j] = (centres[j - 1] + centres[j]) / 2 if j > 0 else centres[0] - (centres[min(1, n - 1)] - centres[0]) / 2
  }
  return pivots
}

// mesh_keep_alpha keeps the triangles whose corners' colour alpha all lie within [lo, hi], the
// rest dropped: the part of a painted mesh one material draws (a glowing blade, a plain hilt).
mesh_keep_alpha :: proc(mesh: Mesh, lo, hi: f32) -> Mesh {
  within :: proc(v: Vertex, lo, hi: f32) -> bool {
    return v.color.a >= lo && v.color.a <= hi
  }
  indices := make([dynamic]u32, 0, len(mesh.indices))
  for t := 0; t + 2 < len(mesh.indices); t += 3 {
    a, b, c := mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]
    if within(mesh.vertices[a], lo, hi) && within(mesh.vertices[b], lo, hi) && within(mesh.vertices[c], lo, hi) do append(&indices, a, b, c)
  }
  return {vertices = slice.clone(mesh.vertices), skinnings = slice.clone(mesh.skinnings), indices = indices[:]}
}
