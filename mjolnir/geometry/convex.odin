package geometry

import "core:math/linalg"

// convex_distance is the distance between the convex hulls of point sets a and b, 0 where they meet. GJK: a simplex of
// points of the Minkowski difference a - b walks toward the origin, which is inside the difference exactly when the
// hulls overlap.
convex_distance :: proc "contextless" (a, b: [][3]f32) -> f32 {
  simplex: [4][3]f32
  n := 0
  v := a[0] - b[0]
  for _ in 0 ..< 64 {
    vv := linalg.dot(v, v)
    if vv < 1e-14 do return 0
    w := support(a, -v) - support(b, v)
    if vv - linalg.dot(v, w) <= 1e-6 * vv do break
    simplex[n] = w
    v, n = simplex_nearest(&simplex, n + 1)
    if n == 4 do return 0
  }
  return linalg.length(v)
}

@(private = "file")
support :: proc "contextless" (points: [][3]f32, d: [3]f32) -> [3]f32 {
  best, far := points[0], linalg.dot(points[0], d)
  for p in points[1:] do if x := linalg.dot(p, d); x > far do best, far = p, x
  return best
}

// simplex_nearest is the point of the simplex (its first n points) nearest the origin, the simplex cut to the fewest
// points that span it.
@(private = "file")
simplex_nearest :: proc "contextless" (s: ^[4][3]f32, n: int) -> ([3]f32, int) {
  switch n {
  case 1:
    return s[0], 1
  case 2:
    return segment_nearest(s)
  case 3:
    return triangle_nearest(s)
  }
  a, b, c, d := s[0], s[1], s[2], s[3]
  faces := [4][4][3]f32{{a, b, c, d}, {a, c, d, b}, {a, d, b, c}, {b, d, c, a}}
  best, kept := [3]f32{}, 4
  nearest := max(f32)
  for f in faces {
    normal := linalg.cross(f[1] - f[0], f[2] - f[0])
    side, opposite := linalg.dot(normal, -f[0]), linalg.dot(normal, f[3] - f[0])
    if side * opposite > 0 && abs(opposite) > 1e-12 do continue
    face := [4][3]f32{f[0], f[1], f[2], {}}
    p, k := triangle_nearest(&face)
    if l := linalg.dot(p, p); l < nearest do best, kept, nearest, s^ = p, k, l, face
  }
  return best, kept
}

@(private = "file")
segment_nearest :: proc "contextless" (s: ^[4][3]f32) -> ([3]f32, int) {
  a, b := s[0], s[1]
  ab := b - a
  t := -linalg.dot(a, ab) / max(linalg.dot(ab, ab), 1e-20)
  if t <= 0 do return a, 1
  if t >= 1 {
    s[0] = b
    return b, 1
  }
  return a + t * ab, 2
}

// triangle_nearest finds the Voronoi region of the triangle the origin lies in (Ericson, Real-Time Collision Detection
// 5.1.5): a corner, an edge or the face.
@(private = "file")
triangle_nearest :: proc "contextless" (s: ^[4][3]f32) -> ([3]f32, int) {
  a, b, c := s[0], s[1], s[2]
  ab, ac := b - a, c - a
  d1, d2 := linalg.dot(ab, -a), linalg.dot(ac, -a)
  if d1 <= 0 && d2 <= 0 do return a, 1
  d3, d4 := linalg.dot(ab, -b), linalg.dot(ac, -b)
  if d3 >= 0 && d4 <= d3 {
    s[0] = b
    return b, 1
  }
  vc := d1 * d4 - d3 * d2
  if vc <= 0 && d1 >= 0 && d3 <= 0 do return a + d1 / (d1 - d3) * ab, 2
  d5, d6 := linalg.dot(ab, -c), linalg.dot(ac, -c)
  if d6 >= 0 && d5 <= d6 {
    s[0] = c
    return c, 1
  }
  vb := d5 * d2 - d1 * d6
  if vb <= 0 && d2 >= 0 && d6 <= 0 {
    s[1] = c
    return a + d2 / (d2 - d6) * ac, 2
  }
  va := d3 * d6 - d5 * d4
  if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 {
    s[0], s[1] = b, c
    return b + (d4 - d3) / ((d4 - d3) + (d5 - d6)) * (c - b), 2
  }
  total := va + vb + vc
  return a + ab * (vb / total) + ac * (vc / total), 3
}
