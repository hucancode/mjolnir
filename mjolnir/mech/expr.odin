package mech

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

// Expressions are Blender's simple driver expressions, evaluated as Blender evaluates them: numbers, the names of
// variables, + - * /, unary -, comparisons (not chained), and, or, not, `a if c else b`, the
// constants pi, True, False, the time `frame` (a variable of that name hides it) and the functions in FUNCTIONS. One compiles to a program of Ops run on a small stack.

Code :: enum u8 {
  CONST,
  LOAD,
  FRAME,
  NEG,
  NOT,
  ADD,
  SUB,
  MUL,
  DIV,
  LT,
  LE,
  GT,
  GE,
  EQ,
  NE,
  AND,
  OR,
  SELECT,
  CALL,
  STORE,
}

Function :: enum u8 {
  ABS,
  FLOOR,
  CEIL,
  TRUNC,
  SIN,
  COS,
  TAN,
  ASIN,
  ACOS,
  ATAN,
  ATAN2,
  EXP,
  LOG,
  SQRT,
  POW,
  FMOD,
  MIN,
  MAX,
  RADIANS,
  DEGREES,
  LERP,
  CLAMP,
  CLAMP01,
  SMOOTHSTEP,
}

// FUNCTIONS are the functions an expression may call, by name, and how many arguments each takes (min and max take
// any number from 1, chained two at a time; clamp takes 1 or 3).
@(rodata)
FUNCTIONS := [?]struct {
  name:  string,
  fn:    Function,
  arity: int,
}{
  {"abs", .ABS, 1},
  {"fabs", .ABS, 1},
  {"floor", .FLOOR, 1},
  {"ceil", .CEIL, 1},
  {"trunc", .TRUNC, 1},
  {"int", .TRUNC, 1},
  {"sin", .SIN, 1},
  {"cos", .COS, 1},
  {"tan", .TAN, 1},
  {"asin", .ASIN, 1},
  {"acos", .ACOS, 1},
  {"atan", .ATAN, 1},
  {"atan2", .ATAN2, 2},
  {"exp", .EXP, 1},
  {"log", .LOG, 1},
  {"sqrt", .SQRT, 1},
  {"pow", .POW, 2},
  {"fmod", .FMOD, 2},
  {"min", .MIN, -1},
  {"max", .MAX, -1},
  {"radians", .RADIANS, 1},
  {"degrees", .DEGREES, 1},
  {"lerp", .LERP, 3},
  {"clamp", .CLAMP, 3},
  {"smoothstep", .SMOOTHSTEP, 3},
}

// Op is one step of a program: CONST pushes `constant`, LOAD pushes value `index`, FRAME the time in frames, CALL calls function `index` on its
// arguments, STORE pops the top into value `index`, the rest work on the top of the stack.
Op :: struct {
  code:     Code,
  index:    i32,
  constant: f32,
}

// EXPR_DEPTH is the deepest stack a program may use.
EXPR_DEPTH :: 32

@(private = "file")
Parser :: struct {
  text:  string,
  at:    int,
  names: []string,
  slots: []i32,
  ops:   ^[dynamic]Op,
  error: string,
}

// expr_compile appends the program of `text` to `ops`, each variable `names[k]` loading value `slots[k]`. On failure
// it appends nothing and says why.
expr_compile :: proc(text: string, names: []string, slots: []i32, ops: ^[dynamic]Op) -> (error: string, ok: bool) {
  start := len(ops)
  p := Parser{text = text, names = names, slots = slots, ops = ops}
  parse_ternary(&p)
  skip_space(&p)
  if p.error == "" && p.at < len(p.text) do p.error = fmt.tprintf("unexpected %q", p.text[p.at:])
  if p.error == "" && expr_depth(ops[start:]) > EXPR_DEPTH do p.error = "too deeply nested"
  if p.error != "" {
    resize(ops, start)
    return p.error, false
  }
  return "", true
}

// expr_depth is how deep a program's stack goes.
expr_depth :: proc(program: []Op) -> int {
  depth, deepest := 0, 0
  for op in program {
    depth += op_effect(op)
    deepest = max(deepest, depth)
  }
  return deepest
}

@(private = "file")
op_effect :: proc(op: Op) -> int {
  switch op.code {
  case .CONST, .LOAD, .FRAME:
    return 1
  case .NEG, .NOT:
    return 0
  case .SELECT:
    return -2
  case .CALL:
    return 1 - function_arity(Function(op.index))
  case .ADD, .SUB, .MUL, .DIV, .LT, .LE, .GT, .GE, .EQ, .NE, .AND, .OR, .STORE:
  }
  return -1
}

@(private = "file")
function_arity :: proc(f: Function) -> int {
  #partial switch f {
  case .CLAMP01:
    return 1
  case .MIN, .MAX:
    return 2
  }
  for entry in FUNCTIONS do if entry.fn == f do return entry.arity
  return 1
}

// expr_eval runs `program` on `values` at `frame`.
expr_eval :: proc(program: []Op, values: []f32, frame: f32 = 0) -> f32 {
  stack: [EXPR_DEPTH]f32
  top := 0
  for op in program {
    switch op.code {
    case .CONST:
      stack[top] = op.constant
      top += 1
    case .LOAD:
      stack[top] = values[op.index]
      top += 1
    case .FRAME:
      stack[top] = frame
      top += 1
    case .STORE:
      top -= 1
      values[op.index] = stack[top]
    case .NEG:
      stack[top - 1] = -stack[top - 1]
    case .NOT:
      stack[top - 1] = f32(int(stack[top - 1] == 0))
    case .SELECT:
      top -= 2
      stack[top - 1] = stack[top - 1] if stack[top] != 0 else stack[top + 1]
    case .CALL:
      n := function_arity(Function(op.index))
      top -= n
      stack[top] = call(Function(op.index), stack[top:top + n])
      top += 1
    case .ADD, .SUB, .MUL, .DIV, .LT, .LE, .GT, .GE, .EQ, .NE, .AND, .OR:
      top -= 1
      stack[top - 1] = binary(op.code, stack[top - 1], stack[top])
    }
  }
  return stack[0] if top > 0 else 0
}

@(private = "file")
binary :: proc(code: Code, a, b: f32) -> f32 {
  #partial switch code {
  case .ADD:
    return a + b
  case .SUB:
    return a - b
  case .MUL:
    return a * b
  case .DIV:
    return a / b
  case .LT:
    return f32(int(a < b))
  case .LE:
    return f32(int(a <= b))
  case .GT:
    return f32(int(a > b))
  case .GE:
    return f32(int(a >= b))
  case .EQ:
    return f32(int(a == b))
  case .NE:
    return f32(int(a != b))
  case .AND:
    return b if a != 0 else a
  case .OR:
    return a if a != 0 else b
  }
  return 0
}

@(private = "file")
call :: proc(f: Function, a: []f32) -> f32 {
  switch f {
  case .ABS:
    return abs(a[0])
  case .FLOOR:
    return math.floor(a[0])
  case .CEIL:
    return math.ceil(a[0])
  case .TRUNC:
    return math.trunc(a[0])
  case .SIN:
    return math.sin(a[0])
  case .COS:
    return math.cos(a[0])
  case .TAN:
    return math.tan(a[0])
  case .ASIN:
    return math.asin(a[0])
  case .ACOS:
    return math.acos(a[0])
  case .ATAN:
    return math.atan(a[0])
  case .ATAN2:
    return math.atan2(a[0], a[1])
  case .EXP:
    return math.exp(a[0])
  case .LOG:
    return math.ln(a[0])
  case .SQRT:
    return math.sqrt(a[0])
  case .POW:
    return math.pow(a[0], a[1])
  case .FMOD:
    return math.mod(a[0], a[1])
  case .MIN:
    return min(a[0], a[1])
  case .MAX:
    return max(a[0], a[1])
  case .RADIANS:
    return a[0] * math.RAD_PER_DEG
  case .DEGREES:
    return a[0] * math.DEG_PER_RAD
  case .LERP:
    return a[0] + (a[1] - a[0]) * a[2]
  case .CLAMP:
    return clamp(a[0], a[1], a[2])
  case .CLAMP01:
    return clamp(a[0], 0, 1)
  case .SMOOTHSTEP:
    t := clamp((a[2] - a[0]) / (a[1] - a[0]), 0, 1)
    return t * t * (3 - 2 * t)
  }
  return 0
}

@(private = "file")
emit :: proc(p: ^Parser, code: Code, index: i32 = 0, constant: f32 = 0) {
  append(p.ops, Op{code, index, constant})
}

@(private = "file")
skip_space :: proc(p: ^Parser) {
  for p.at < len(p.text) && strings.is_space(rune(p.text[p.at])) do p.at += 1
}

@(private = "file")
is_word :: proc(c: u8) -> bool {
  return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

// peek is the next token: a word, a number or an operator of one or two characters.
@(private = "file")
peek :: proc(p: ^Parser) -> string {
  skip_space(p)
  if p.at >= len(p.text) do return ""
  end := p.at
  c := p.text[p.at]
  switch {
  case is_word(c) || c == '.':
    for end < len(p.text) && (is_word(p.text[end]) || p.text[end] == '.') do end += 1
    if (c >= '0' && c <= '9') || c == '.' do for end < len(p.text) && (p.text[end - 1] == 'e' || p.text[end - 1] == 'E') && (p.text[end] == '-' || p.text[end] == '+') {
      end += 1
      for end < len(p.text) && is_word(p.text[end]) do end += 1
    }
  case strings.has_prefix(p.text[p.at:], "<=") || strings.has_prefix(p.text[p.at:], ">=") || strings.has_prefix(p.text[p.at:], "==") || strings.has_prefix(p.text[p.at:], "!="):
    end += 2
  case:
    end += 1
  }
  return p.text[p.at:end]
}

@(private = "file")
take :: proc(p: ^Parser, token: string) -> bool {
  if p.error != "" || peek(p) != token do return false
  p.at += len(token)
  return true
}

@(private = "file")
expect :: proc(p: ^Parser, token: string) {
  if !take(p, token) && p.error == "" do p.error = fmt.tprintf("expected %q", token)
}

@(private = "file")
parse_ternary :: proc(p: ^Parser) {
  parse_or(p)
  if take(p, "if") {
    parse_or(p)
    expect(p, "else")
    parse_ternary(p)
    emit(p, .SELECT)
  }
}

@(private = "file")
parse_or :: proc(p: ^Parser) {
  parse_and(p)
  for take(p, "or") {
    parse_and(p)
    emit(p, .OR)
  }
}

@(private = "file")
parse_and :: proc(p: ^Parser) {
  parse_not(p)
  for take(p, "and") {
    parse_not(p)
    emit(p, .AND)
  }
}

@(private = "file")
parse_not :: proc(p: ^Parser) {
  if take(p, "not") {
    parse_not(p)
    emit(p, .NOT)
    return
  }
  parse_compare(p)
}

@(private = "file")
COMPARE := [?]struct {
  token: string,
  code:  Code,
}{{"<=", .LE}, {">=", .GE}, {"==", .EQ}, {"!=", .NE}, {"<", .LT}, {">", .GT}}

@(private = "file")
parse_compare :: proc(p: ^Parser) {
  parse_sum(p)
  for c in COMPARE do if take(p, c.token) {
    parse_sum(p)
    emit(p, c.code)
    for again in COMPARE do if peek(p) == again.token && p.error == "" do p.error = "chained comparisons are not supported"
    return
  }
}

@(private = "file")
parse_sum :: proc(p: ^Parser) {
  parse_term(p)
  for p.error == "" {
    switch {
    case take(p, "+"):
      parse_term(p)
      emit(p, .ADD)
    case take(p, "-"):
      parse_term(p)
      emit(p, .SUB)
    case:
      return
    }
  }
}

@(private = "file")
parse_term :: proc(p: ^Parser) {
  parse_unary(p)
  for p.error == "" {
    switch {
    case take(p, "*"):
      parse_unary(p)
      emit(p, .MUL)
    case take(p, "/"):
      parse_unary(p)
      emit(p, .DIV)
    case:
      return
    }
  }
}

@(private = "file")
parse_unary :: proc(p: ^Parser) {
  switch {
  case take(p, "-"):
    parse_unary(p)
    emit(p, .NEG)
  case take(p, "+"):
    parse_unary(p)
  case:
    parse_atom(p)
  }
}

@(private = "file")
parse_atom :: proc(p: ^Parser) {
  if p.error != "" do return
  token := peek(p)
  switch {
  case token == "":
    p.error = "unexpected end"
  case take(p, "("):
    parse_ternary(p)
    expect(p, ")")
  case (token[0] >= '0' && token[0] <= '9') || token[0] == '.':
    p.at += len(token)
    n, ok := strconv.parse_f32(token)
    if !ok do p.error = fmt.tprintf("bad number %q", token)
    emit(p, .CONST, constant = n)
  case is_word(token[0]):
    p.at += len(token)
    if take(p, "(") {
      parse_call(p, token)
      return
    }
    parse_name(p, token)
  case:
    p.error = fmt.tprintf("unexpected %q", token)
  }
}

@(private = "file")
parse_name :: proc(p: ^Parser, name: string) {
  switch name {
  case "pi":
    emit(p, .CONST, constant = math.PI)
    return
  case "True":
    emit(p, .CONST, constant = 1)
    return
  case "False":
    emit(p, .CONST, constant = 0)
    return
  }
  for n, k in p.names do if n == name {
    emit(p, .LOAD, p.slots[k])
    return
  }
  if name == "frame" {
    emit(p, .FRAME)
    return
  }
  p.error = fmt.tprintf("no variable %q", name)
}

@(private = "file")
parse_call :: proc(p: ^Parser, name: string) {
  entry := -1
  for e, k in FUNCTIONS do if e.name == name do entry = k
  if entry < 0 {
    p.error = fmt.tprintf("no function %q", name)
    return
  }
  f := FUNCTIONS[entry]
  count := 0
  for p.error == "" && peek(p) != ")" {
    if count > 0 do expect(p, ",")
    parse_ternary(p)
    count += 1
    if f.arity < 0 && count > 1 do emit(p, .CALL, i32(f.fn))
  }
  expect(p, ")")
  switch {
  case f.fn == .CLAMP && count == 1:
    emit(p, .CALL, i32(Function.CLAMP01))
  case f.arity < 0 && count >= 1:
  case count != f.arity:
    if p.error == "" do p.error = fmt.tprintf("%s takes %d arguments, not %d", name, f.arity, count)
  case:
    emit(p, .CALL, i32(f.fn))
  }
}
