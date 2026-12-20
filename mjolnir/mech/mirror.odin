package mech

import "core:strings"

@(private)
SIDES :: [][2]string{{"l", "r"}, {"left", "right"}}

// flip_name is `name` seen from the other side of a creature: its first token (split at '.', '_' and '-') that is a
// side, l/r or left/right in any case, swaps with its pair, keeping its case style; later ones are part of the name
// (a toe `l_toe_l` is the left side's left toe).
@(private)
flip_name :: proc(name: string) -> (string, bool) {
  out := make([dynamic]u8, context.temp_allocator)
  flipped := false
  start := 0
  emit :: proc(out: ^[dynamic]u8, token: string, flipped: ^bool) {
    if !flipped^ do for pair in SIDES do for k in 0 ..< 2 do if strings.equal_fold(token, pair[k]) {
      other := pair[1 - k]
      upper := token[0] >= 'A' && token[0] <= 'Z'
      all_upper := upper && (len(token) == 1 || token[1] >= 'A' && token[1] <= 'Z')
      for c, i in transmute([]u8)other {
        append(out, c - 32 if (all_upper || upper && i == 0) && c >= 'a' else c)
      }
      flipped^ = true
      return
    }
    append(out, ..transmute([]u8)token)
  }
  for i in 0 ..= len(name) {
    if i == len(name) || name[i] == '.' || name[i] == '_' || name[i] == '-' {
      emit(&out, name[start:i], &flipped)
      if i < len(name) do append(&out, name[i])
      start = i + 1
    }
  }
  return string(out[:]), flipped
}

// mirror_faults finds the pieces whose flipped-name partner is not their reflection across x: rest placement, rotation
// stops (a turn about x keeps its stops, a turn about y or z reverses them), free axes and nodes. The fault value is the
// worst rest placement error, 0 where the pieces differ some other way.
@(private)
mirror_faults :: proc(rig: Rig, out: ^[dynamic]Problem) {
  world := make([]Mat, len(rig.pieces), context.temp_allocator)
  rest := rig_values(rig, context.temp_allocator)
  for p, i in rig.pieces do for axis in p.free do rest[slot_of(i, axis)] = 0
  pieces_world(rig, rest, IDENTITY, world)
  reflect := Mat(1)
  reflect[0, 0] = -1
  for p, i in rig.pieces {
    name, flipped := flip_name(p.name)
    if !flipped || p.name > name do continue
    j, found := piece_find(rig, name)
    if !found do continue
    error: f32
    mirrored := reflect * world[i] * reflect
    for r in 0 ..< 4 do for c in 0 ..< 4 do error = max(error, abs(mirrored[r, c] - world[j][r, c]))
    q := rig.pieces[j]
    same := error <= 5e-3 && p.free == q.free
    nodes: [2]int
    for n in rig.nodes {
      if int(n.piece) == i do nodes[0] += 1
      if int(n.piece) == j do nodes[1] += 1
    }
    same &&= nodes[0] == nodes[1]
    for axis in p.free {
      lo, hi := p.lo[axis], p.hi[axis]
      if axis == .ROTATE_Y || axis == .ROTATE_Z do lo, hi = -hi, -lo
      if axis <= .ROTATE_Z && (abs(q.lo[axis] - lo) > 1e-4 || abs(q.hi[axis] - hi) > 1e-4) do same = false
    }
    if !same do append(out, Problem{fault = .MIRROR, piece = p.name, value = error, nodes = {-1, -1}})
  }
}
