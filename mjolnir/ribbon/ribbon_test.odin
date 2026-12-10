#+build !js
#+private
package ribbon

import "core:math/linalg"
import "core:testing"

// A pinned ribbon dragged along trails behind its head at its rest length, the head never leaving
// where it is pinned.
@(test)
test_pinned_ribbon_trails_at_rest_length :: proc(t: ^testing.T) {
  s: System
  testing.expect(t, init(&s, 4))
  defer shutdown(&s)
  k := ribbon_create(&s, make_ribbon(points = 5, length = 4, drag = 4))
  r := spawn(&s, k, {0, 0, 0})
  for tick in 1 ..= 240 {
    head := [3]f32{f32(tick) * 0.05, 0, 0}
    pin(&s, r, head)
    step(&s, SUBSTEP)
    testing.expect_value(t, s.points[r.index][0], head)
  }
  p := s.points[r.index]
  for j in 1 ..< 5 do testing.expect(t, abs(linalg.length(p[j] - p[j - 1]) - 1) < 0.02)
  testing.expect(t, p[4].x < p[0].x - 3.9, "the tail trails behind the head")
}

// A released ribbon falls free and lives its fade, then is gone; pinning it does nothing.
@(test)
test_released_ribbon_falls_and_fades_out :: proc(t: ^testing.T) {
  s: System
  testing.expect(t, init(&s, 4))
  defer shutdown(&s)
  k := ribbon_create(&s, make_ribbon(points = 4, weight = 10, fade = 0.5))
  r := spawn(&s, k, {0, 0, 0})
  step(&s, 0.1)
  release(&s, r)
  pin(&s, r, {100, 0, 0})
  for _ in 0 ..< 59 do step(&s, SUBSTEP)
  testing.expect(t, alive(&s, r), "still fading within its fade")
  testing.expect(t, s.points[r.index][0].y < 0, "the released head falls")
  testing.expect(t, s.points[r.index][0].x < 1, "a released head is not pinned")
  step(&s, 2 * SUBSTEP)
  testing.expect(t, !alive(&s, r), "gone once faded out")
}
