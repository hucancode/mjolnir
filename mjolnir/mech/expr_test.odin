#+build !js
package mech

import "core:math"
import "core:testing"

@(private = "file")
run :: proc(text: string, x: f32 = 0, y: f32 = 0) -> (f32, bool) {
  ops := make([dynamic]Op, context.temp_allocator)
  if _, ok := expr_compile(text, {"x", "y"}, {0, 1}, &ops); !ok do return 0, false
  return expr_eval(ops[:], {x, y}), true
}

@(private = "file")
is :: proc(t: ^testing.T, text: string, want: f32, x: f32 = 0, y: f32 = 0, loc := #caller_location) {
  got, ok := run(text, x, y)
  testing.expectf(t, ok && abs(got - want) < 1e-5, "%s = %v, want %v", text, got, want, loc = loc)
}

@(test)
test_an_expression_reads_as_python_does :: proc(t: ^testing.T) {
  is(t, "1 + 2 * 3", 7)
  is(t, "(1 + 2) * 3", 9)
  is(t, "-2 * 2", -4)
  is(t, "pow(2, 3)", 8)
  is(t, "x - y - 1", 1, 5, 3)
  is(t, "x / y * 2", 5, 5, 2)
  is(t, "1.5e1 + .5", 15.5)
}

@(test)
test_logic_picks_operands_and_a_conditional_picks_a_branch :: proc(t: ^testing.T) {
  is(t, "x and y", 3, 2, 3)
  is(t, "x and y", 0, 0, 3)
  is(t, "x or y", 2, 2, 3)
  is(t, "x or y", 3, 0, 3)
  is(t, "not x", 1, 0)
  is(t, "x < y", 1, 1, 2)
  is(t, "x >= y", 0, 1, 2)
  is(t, "x if x > 0 else -x", 3, -3)
  is(t, "1 if x < 0 else 2 if x < 1 else 3", 2, 0.5)
}

@(test)
test_functions_follow_blenders_drivers :: proc(t: ^testing.T) {
  is(t, "smoothstep(0, 2, 1)", 0.5)
  is(t, "smoothstep(2, 0, 3)", 0)
  is(t, "clamp(1.5)", 1)
  is(t, "clamp(x, -1, 1)", -1, -4)
  is(t, "lerp(2, 4, 0.25)", 2.5)
  is(t, "min(3, x, 2)", -1, -1)
  is(t, "max(x)", 7, 7)
  is(t, "atan2(1, 0)", math.PI / 2)
  is(t, "degrees(pi)", 180)
  is(t, "acos(clamp(x, -1, 1))", 0, 2)
  is(t, "sqrt(x * x + y * y)", 5, 3, 4)
}

@(test)
test_what_blender_cannot_run_does_not_compile :: proc(t: ^testing.T) {
  for text in ([]string{"x % 2", "x ** 2", "hypot(x, y)", "copysign(x, y)", "foo(x)", "z + 1", "x < y < 1", "sin(x, y)", "(x", "x +", "x y", "x[0]"}) {
    _, ok := run(text)
    testing.expectf(t, !ok, "%q should not compile", text)
  }
}

@(test)
test_a_failed_compile_leaves_the_program_as_it_was :: proc(t: ^testing.T) {
  ops := make([dynamic]Op, context.temp_allocator)
  expr_compile("x + 1", {"x"}, {0}, &ops)
  n := len(ops)
  _, ok := expr_compile("x + nothing", {"x"}, {0}, &ops)
  testing.expect(t, !ok)
  testing.expect_value(t, len(ops), n)
}
