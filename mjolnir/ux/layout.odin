package ux

import "../containers"
import "../font"
import "../ui"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

@(private = "file")
ALIGN_FACTOR := [Align]f32 {
  .START  = 0,
  .CENTER = 0.5,
  .END    = 1,
}

// update brings the layout and the mesh up to date for a window of `window` units
// (render.window_size) at `dpi` framebuffer pixels per unit, with text measured and drawn in the font
// of `fonts` a node names (Node.font, font.id), the first when none does (none for a tree without
// text; pass the same fonts every time). Every node is laid out in the
// reference frame scaled up or down until one axis matches the window, so the window is the
// reference widened on the other axis; roots sit in it as ABSOLUTE nodes do in their parent.
// Rects, clips, lines and the mesh come out in window pixels, the mesh's edges and glyphs on
// framebuffer pixels. A press on the focused text places its caret, which the text scrolls to keep
// in view. Only what changed since the last update is redone; it returns what it redid.
update :: proc(self: ^UI, window: [2]f32, fonts: []^font.Font, dpi: f32 = 1) -> (laid_out, painted: bool) {
  n := int(self.slots.high_water)
  frame := ui.frame(self.reference, window)
  laid_out = self.dirty || frame != self.frame || dpi != self.dpi || n != len(self.last_nodes) || self.font_size != self.last_font
  self.dpi = dpi
  painted = laid_out || self.hovered != self.last_hovered || self.pressed != self.last_pressed
  painted ||= self.focused != self.last_focused || [2]int{self.caret, self.mark} != self.last_caret || self.text_press != .NONE
  painted ||= len(self.styles) != len(self.last_styles) || mem.compare(slice.to_bytes(self.styles[:]), slice.to_bytes(self.last_styles[:])) != 0
  if !laid_out && mem.compare(slice.to_bytes(self.nodes[:n]), slice.to_bytes(self.last_nodes[:])) != 0 {
    painted = true
    // the layout inputs are the bytes before the looks
    for &last, i in self.last_nodes {
      laid_out ||= mem.compare_ptrs(&self.nodes[i], &last, int(offset_of(Node, style))) != 0
    }
  }
  if laid_out do layout(self, frame, fonts)
  if len(fonts) > 0 && edit_caret(self, fonts) {
    layout(self, frame, fonts)
    laid_out, painted = true, true
  }
  if !painted do return
  paint(self, fonts, dpi)
  self.dirty = false
  self.last_font = self.font_size
  self.last_hovered, self.last_pressed, self.last_focused = self.hovered, self.pressed, self.focused
  self.last_caret = {self.caret, self.mark}
  resize(&self.last_nodes, n)
  copy(self.last_nodes[:], self.nodes[:n])
  resize(&self.last_styles, len(self.styles))
  copy(self.last_styles[:], self.styles[:])
  return
}

// Places the focused text's caret where a press on it landed, then scrolls the text to show the
// caret; true when the scroll changed, which needs another layout.
@(private = "file")
edit_caret :: proc(self: ^UI, fonts: []^font.Font) -> bool {
  h := self.focused
  nd, ok := node(self, h)
  if !ok || !nd.editable || int(h.index) >= len(self.rects) || len(lines(self, h)) == 0 {
    self.text_press = .NONE
    return false
  }
  if self.text_press != .NONE {
    line := lines(self, h)[0]
    best, best_d := line.start, max(f32)
    for at := line.start; at <= line.end; {
      if d := abs(caret_x(self, h, fonts, at) - self.cursor.x); d < best_d do best, best_d = at, d
      if at == line.end do break
      _, size := utf8.decode_rune_in_string(nd.text[at:])
      at += size
    }
    self.caret = best
    if self.text_press == .PLACE do self.mark = best
    self.text_press = .NONE
  }
  r := self.rects[h.index]
  s := self.frame.scale
  left := r.pos.x + nd.padding[0] * s
  right := r.pos.x + r.size.x - nd.padding[2] * s
  x := caret_x(self, h, fonts, self.caret)
  shift: f32
  if x > right do shift = x - right
  else if x < left do shift = x - left
  // no blank past the end while the text is scrolled
  else if end := caret_x(self, h, fonts, len(nd.text)); nd.scroll.x > 0 && end < right do shift = max(end - right, -nd.scroll.x * s)
  if abs(shift) < 0.01 do return false
  nd.scroll.x = max(nd.scroll.x + shift / s, 0)
  return true
}

// A fixed sequence of passes over the nodes in tree order: widths resolve before text wraps,
// heights after.
@(private = "file")
layout :: proc(self: ^UI, frame: ui.Frame, fonts: []^font.Font) {
  self.frame = frame
  n := int(self.slots.high_water)
  resize(&self.rects, n)
  resize(&self.clips, n)
  resize(&self.dividers, n)
  resize(&self.line_ranges, n)
  resize(&self.fit, n)
  resize(&self.shown, n)
  resize(&self.depth_z, n)
  resize(&self.child_first, n)
  resize(&self.child_count, n)
  build_tree(self)
  fit_axis(self, fonts, 0)
  size_axis(self, 0)
  wrap_text(self, fonts)
  fit_axis(self, fonts, 1)
  size_axis(self, 1)
  place(self, fonts)
  to_window(self)
}

@(private)
children_of :: #force_inline proc(self: ^UI, i: u32) -> []u32 {
  return self.children[self.child_first[i]:][:self.child_count[i]]
}

// Index of a node's parent, or -1 for a root (no parent, or a stale one).
@(private)
parent_of :: proc(self: ^UI, i: u32) -> int {
  p := self.nodes[i].parent
  if !containers.slots_valid(&self.slots, p) do return -1
  return int(p.index)
}

// Sort node indices by `key`, then by index: one u64 sort.
@(private = "file")
sort_indices :: proc(indices: []u32, key: proc(self: ^UI, i: u32) -> i32, self: ^UI) {
  keys := make([]u64, len(indices), context.temp_allocator)
  // flipping the sign bit orders signed keys as unsigned
  for i, k in indices do keys[k] = u64(u32(key(self, i)) ~ 0x8000_0000) << 32 | u64(i)
  slice.sort(keys)
  for key, k in keys do indices[k] = u32(key)
}

// CSR child lists in flow order, and `topo`: every live node, parents
// before children, roots first.
@(private = "file")
build_tree :: proc(self: ^UI) {
  clear(&self.topo)
  slice.zero(self.child_count[:])
  c: u32
  for i in containers.slots_next(&self.slots, &c) {
    p := parent_of(self, i)
    if p < 0 do append(&self.topo, i)
    else do self.child_count[p] += 1
  }
  total: u32
  for count, i in self.child_count {
    self.child_first[i] = total
    total += count
  }
  resize(&self.children, int(total))
  fill := make([]u32, len(self.child_count), context.temp_allocator)
  c = 0
  for i in containers.slots_next(&self.slots, &c) {
    p := parent_of(self, i)
    if p < 0 do continue
    self.children[self.child_first[p] + fill[p]] = i
    fill[p] += 1
  }
  order :: proc(self: ^UI, i: u32) -> i32 {return self.nodes[i].order}
  sort_indices(self.topo[:], order, self)
  for count, i in self.child_count do if count > 1 do sort_indices(children_of(self, u32(i)), order, self)
  for k := 0; k < len(self.topo); k += 1 do append(&self.topo, ..children_of(self, self.topo[k]))
}

// measure and line_height are font's, in reference units, at the size the text is drawn at: the
// framebuffer pixels of `size` reference units, rounded as paint rounds them. Glyph advances are
// whole pixels at each size, so text measured at the reference size and drawn larger comes out
// wider than measured (a long line overflowing its box).
@(private = "file")
text_scale :: proc(self: ^UI) -> f32 {
  k := self.frame.scale * (self.dpi if self.dpi > 0 else 1)
  return k if k > 0 else 1
}
@(private = "file")
measure :: proc(self: ^UI, f: ^font.Font, text: string, size: f32) -> f32 {
  k := text_scale(self)
  return font.measure(f, text, max(math.round(size * k), 1)) / k
}
@(private = "file")
line_height :: proc(self: ^UI, f: ^font.Font, size: f32) -> f32 {
  k := text_scale(self)
  return font.line_height(f, max(math.round(size * k), 1)) / k
}

// The font size a text node is laid out at, in reference units.
@(private = "file")
text_size :: proc(self: ^UI, nd: ^Node) -> f32 {
  return nd.font_size if nd.font_size > 0 else self.font_size
}

// Padding along `axis`, both sides.
@(private = "file")
padding :: proc(nd: ^Node, axis: int) -> f32 {
  return nd.padding[axis] + nd.padding[axis + 2]
}

@(private = "file")
flow_axis :: proc(nd: ^Node) -> int {
  return 0 if nd.direction == .ROW else 1
}

// Whether a child takes part in its parent's flow.
@(private = "file")
flows :: proc(nd: ^Node) -> bool {
  return nd.position == .FLOW && !nd.hidden
}

// Content size along `axis`, children before parents: flow children summed
// along the flow axis (plus gaps) or the largest across it, text, padding.
// A FIXED child counts its size, a PERCENT one nothing, a clipping one its least.
@(private = "file")
fit_axis :: proc(self: ^UI, fonts: []^font.Font, axis: int) {
  #reverse for i in self.topo {
    nd := &self.nodes[i]
    main := flow_axis(nd) == axis
    content: f32
    count := 0
    for c in children_of(self, i) {
      cn := &self.nodes[c]
      if !flows(cn) do continue
      s := least(self, c, axis)
      #partial switch cn.size[axis].kind {
      case .FIXED:
        s = cn.size[axis].value
      case .PERCENT:
        s = 0
      }
      content = content + s if main else max(content, s)
      count += 1
    }
    if main && count > 1 do content += nd.gap * f32(count - 1)
    if nd.columns > 0 {
      tracks, _ := grid_tracks(self, i, axis)
      content = 0
      for t in tracks do content += t
      content += nd.gap * f32(max(len(tracks) - 1, 0))
    }
    if len(nd.text) > 0 || nd.editable {
      size := text_size(self, nd)
      f := font.pick(fonts, nd.font)
      if axis == 0 {
        // wrapped text breaks down to its longest word
        text := shown(nd, nd.text)
        if nd.wrap {
          for word in strings.fields_iterator(&text) do content = max(content, measure(self, f, word, size))
        } else {
          for line in strings.split_lines_iterator(&text) do content = max(content, measure(self, f, line, size))
        }
      } else {
        content = max(content, f32(self.line_ranges[i][1]) * line_height(self, f, size))
      }
    }
    self.fit[i][axis] = content + padding(nd, axis)
  }
}

// The least a node shrinks to along `axis` when it does not fit its content: a clipping node
// scrolls what does not fit and a truncating one cuts its lines short, so only its padding counts.
@(private = "file")
least :: proc(self: ^UI, i: u32, axis: int) -> f32 {
  nd := &self.nodes[i]
  if (nd.clip || (nd.truncate && axis == 0)) && nd.size[axis].kind != .FIT do return padding(nd, axis)
  return self.fit[i][axis]
}

// Size along `axis` against a parent content box of `space`; GROW fills it.
@(private = "file")
resolve :: proc(self: ^UI, i: u32, axis: int, space: f32) -> f32 {
  s := self.nodes[i].size[axis]
  switch s.kind {
  case .FIT:
    return self.fit[i][axis]
  case .FIXED:
    return s.value
  case .PERCENT:
    return s.value * space
  case .GROW:
    return max(space, least(self, i, axis))
  }
  return 0
}

// Sizes along `axis`, parents before children; roots against the window. Along a parent's flow axis
// its GROW children share what the others leave, by weight; across it, and
// for absolute children, GROW fills the content box.
@(private = "file")
size_axis :: proc(self: ^UI, axis: int) {
  for i in self.topo {
    nd := &self.nodes[i]
    if parent_of(self, i) < 0 do self.rects[i].size[axis] = resolve(self, i, axis, self.frame.size[axis])
    space := self.rects[i].size[axis] - padding(nd, axis)
    kids := children_of(self, i)
    for c in kids do self.rects[c].size[axis] = resolve(self, c, axis, space)
    if nd.columns > 0 {
      size_grid(self, i, axis, space)
      continue
    }
    if flow_axis(nd) != axis do continue
    free := space
    weights: f32
    count := 0
    for c in kids {
      cn := &self.nodes[c]
      if !flows(cn) do continue
      count += 1
      if cn.size[axis].kind == .GROW {
        self.rects[c].size[axis] = least(self, c, axis)
        weights += cn.size[axis].value if cn.size[axis].value > 0 else 1
      }
      free -= self.rects[c].size[axis]
    }
    free -= nd.gap * f32(max(count - 1, 0))
    if weights == 0 || free <= 0 do continue
    for c in kids {
      cn := &self.nodes[c]
      if !flows(cn) || cn.size[axis].kind != .GROW do continue
      w := cn.size[axis].value if cn.size[axis].value > 0 else 1
      self.rects[c].size[axis] += free * w / weights
    }
  }
}

// A grid's natural tracks along `axis`: the width of each column (axis 0) or the height of each row (axis 1), the
// largest of its children's (a PERCENT child counts nothing), and per track the weight of its GROW children (0: none).
@(private = "file")
grid_tracks :: proc(self: ^UI, i: u32, axis: int) -> (tracks, weights: []f32) {
  nd := &self.nodes[i]
  cols := max(int(nd.columns), 1)
  count := 0
  for c in children_of(self, i) do if flows(&self.nodes[c]) do count += 1
  n := cols if axis == 0 else (count + cols - 1) / cols
  tracks, weights = make([]f32, n, context.temp_allocator), make([]f32, n, context.temp_allocator)
  cell := 0
  for c in children_of(self, i) {
    cn := &self.nodes[c]
    if !flows(cn) do continue
    t := cell % cols if axis == 0 else cell / cols
    cell += 1
    s := least(self, c, axis)
    #partial switch cn.size[axis].kind {
    case .FIXED:
      s = cn.size[axis].value
    case .PERCENT:
      s = 0
    case .GROW:
      weights[t] = max(weights[t], cn.size[axis].value if cn.size[axis].value > 0 else 1)
    }
    tracks[t] = max(tracks[t], s)
  }
  return
}

// Sizes a grid's children along `axis`: the tracks, the grid's free space shared by the GROW tracks, each child its
// track (GROW), a fraction of it (PERCENT) or its own size.
@(private = "file")
size_grid :: proc(self: ^UI, i: u32, axis: int, space: f32) {
  nd := &self.nodes[i]
  tracks, weights := grid_tracks(self, i, axis)
  free := space - nd.gap * f32(max(len(tracks) - 1, 0))
  total: f32
  for t in tracks do free -= t
  for w in weights do total += w
  if total > 0 && free > 0 do for &t, k in tracks do if weights[k] > 0 do t += free * weights[k] / total
  cols := max(int(nd.columns), 1)
  cell := 0
  for c in children_of(self, i) {
    cn := &self.nodes[c]
    if !flows(cn) do continue
    t := cell % cols if axis == 0 else cell / cols
    cell += 1
    #partial switch cn.size[axis].kind {
    case .GROW:
      self.rects[c].size[axis] = tracks[t]
    case .PERCENT:
      self.rects[c].size[axis] = cn.size[axis].value * tracks[t]
    }
  }
}

// A grid's tracks as its children ended up sized: the width of each column and the height of each row.
@(private = "file")
grid_cells :: proc(self: ^UI, i: u32) -> (col_w, row_h: []f32) {
  nd := &self.nodes[i]
  cols := max(int(nd.columns), 1)
  count := 0
  for c in children_of(self, i) do if flows(&self.nodes[c]) do count += 1
  col_w, row_h = make([]f32, cols, context.temp_allocator), make([]f32, (count + cols - 1) / cols, context.temp_allocator)
  cell := 0
  for c in children_of(self, i) {
    if !flows(&self.nodes[c]) do continue
    col_w[cell % cols] = max(col_w[cell % cols], self.rects[c].size.x)
    row_h[cell / cols] = max(row_h[cell / cols], self.rects[c].size.y)
    cell += 1
  }
  return
}

// Break every text node into lines: at newlines, and when `wrap`, before
// the word that would cross the content width; when `truncate`, cut lines that cross it.
@(private = "file")
wrap_text :: proc(self: ^UI, fonts: []^font.Font) {
  clear(&self.lines)
  for i in self.topo {
    nd := &self.nodes[i]
    f := font.pick(fonts, nd.font)
    first := len(self.lines)
    width := self.rects[i].size.x - padding(nd, 0)
    size := text_size(self, nd)
    start := 0
    // an empty edited text keeps one line, for the caret
    for start <= len(nd.text) && (len(nd.text) > 0 || nd.editable) {
      end := strings.index_byte(nd.text[start:], '\n')
      end = len(nd.text) if end < 0 else start + end
      line_start := start
      if nd.wrap {
        // the last space before the line overflows ends it
        for space := line_start; space < end; {
          next := strings.index_byte(nd.text[space + 1:end], ' ')
          next = end if next < 0 else space + 1 + next
          if next > line_start && space > line_start && measure(self, f, shown(nd, nd.text[line_start:next]), size) > width {
            append(&self.lines, Line{start = line_start, end = space})
            line_start = space + 1
          }
          space = next
        }
      }
      append(&self.lines, Line{start = line_start, end = end})
      start = end + 1
    }
    self.line_ranges[i] = {first, len(self.lines) - first}
    for &line in self.lines[first:] do line.width = measure(self, f, shown(nd, nd.text[line.start:line.end]), size)
    if nd.truncate && !nd.wrap do truncate(self, nd, self.lines[first:], width, size, f)
  }
}

// Cuts the lines wider than `width` before the last character that leaves room for ELLIPSIS.
@(private = "file")
truncate :: proc(self: ^UI, nd: ^Node, lines: []Line, width, size: f32, f: ^font.Font) {
  dots := measure(self, f, ELLIPSIS, size)
  for &line in lines {
    if line.width <= width do continue
    end := line.end
    for end > line.start {
      end -= 1
      for end > line.start && !utf8.rune_start(nd.text[end]) do end -= 1
      if measure(self, f, shown(nd, nd.text[line.start:end]), size) + dots <= width do break
    }
    line.end, line.ellipsis = end, true
    line.width = measure(self, f, shown(nd, nd.text[line.start:end]), size) + dots
  }
}

// Positions, text lines, clips, visibility and depth, parents before
// children; then the shown nodes into draw_order by depth, tree order
// breaking ties.
@(private = "file")
place :: proc(self: ^UI, fonts: []^font.Font) {
  clear(&self.divider_offsets)
  for i in self.topo {
    self.dividers[i] = {}
    nd := &self.nodes[i]
    r := &self.rects[i]
    if parent_of(self, i) < 0 {
      r.pos = (self.frame.size - r.size) * nd.anchor + nd.offset
      self.clips[i] = {{}, self.frame.size}
      self.shown[i] = !nd.hidden
      self.depth_z[i] = nd.z
    }
    content_pos := r.pos + {nd.padding[0], nd.padding[1]}
    content_size := r.size - {padding(nd, 0), padding(nd, 1)}
    // text lines, aligned in the content box, scrolled with the children
    if lr := self.line_ranges[i]; lr[1] > 0 {
      lh := line_height(self, font.pick(fonts, nd.font), text_size(self, nd))
      y := content_pos.y + (content_size.y - lh * f32(lr[1])) * ALIGN_FACTOR[nd.align[1]]
      for &line, k in self.lines[lr[0]:][:lr[1]] {
        line.pos = {content_pos.x + (content_size.x - line.width) * ALIGN_FACTOR[nd.align[0]], y + f32(k) * lh} - nd.scroll
      }
    }
    child_clip := ui.intersect(self.clips[i], r^) if nd.clip else self.clips[i]
    m := flow_axis(nd)
    total: f32
    count := 0
    kids := children_of(self, i)
    for c in kids do if flows(&self.nodes[c]) {
      total += self.rects[c].size[m]
      count += 1
    }
    total += nd.gap * f32(max(count - 1, 0))
    cursor := (content_size[m] - total) * ALIGN_FACTOR[nd.align[m]]
    origin := content_pos - nd.scroll
    // a grid's cells: the tracks from the children's sizes, each at its own offset
    cols := max(int(nd.columns), 1)
    col_w, row_h, col_x, row_y: []f32
    if nd.columns > 0 {
      col_w, row_h = grid_cells(self, i)
      col_x, row_y = make([]f32, len(col_w), context.temp_allocator), make([]f32, len(row_h), context.temp_allocator)
      for w, t in col_w do col_x[t] = (col_x[t - 1] + col_w[t - 1] + nd.gap) if t > 0 else 0
      for h, t in row_h do row_y[t] = (row_y[t - 1] + row_h[t - 1] + nd.gap) if t > 0 else 0
      // the dividers sit in the middle of the gaps
      first := u32(len(self.divider_offsets))
      for t in 1 ..< len(col_x) do append(&self.divider_offsets, origin.x - r.pos.x + col_x[t] - nd.gap / 2)
      for t in 1 ..< len(row_y) do append(&self.divider_offsets, origin.y - r.pos.y + row_y[t] - nd.gap / 2)
      self.dividers[i] = {first, u32(max(len(col_x) - 1, 0)), u32(max(len(row_y) - 1, 0))}
    }
    cell := 0
    for c in kids {
      cn := &self.nodes[c]
      cr := &self.rects[c]
      self.clips[c] = child_clip
      self.shown[c] = self.shown[i] && !cn.hidden
      self.depth_z[c] = self.depth_z[i] + cn.z
      if cn.position == .ABSOLUTE {
        cr.pos = r.pos + (r.size - cr.size) * cn.anchor + cn.offset
        continue
      }
      cr.pos = origin
      if !flows(cn) do continue
      if nd.columns > 0 {
        col, row := cell % cols, cell / cols
        cell += 1
        cr.pos += {col_x[col] + (col_w[col] - cr.size.x) * ALIGN_FACTOR[nd.align[0]], row_y[row] + (row_h[row] - cr.size.y) * ALIGN_FACTOR[nd.align[1]]}
        cr.pos += cn.offset
        continue
      }
      cross := 1 - m
      cr.pos[m] += cursor
      cr.pos[cross] += (content_size[cross] - cr.size[cross]) * ALIGN_FACTOR[nd.align[cross]]
      cr.pos += cn.offset
      cursor += cr.size[m] + nd.gap
    }
  }
  clear(&self.draw_order)
  shown := make([dynamic]u32, 0, len(self.topo), context.temp_allocator)
  for i in self.topo do if self.shown[i] do append(&shown, i)
  // stable by depth: keys carry the tree-order position
  keys := make([]u64, len(shown), context.temp_allocator)
  for i, k in shown do keys[k] = u64(u32(self.depth_z[i]) ~ 0x8000_0000) << 32 | u64(k)
  slice.sort(keys)
  for key in keys {
    i := shown[u32(key)]
    append(&self.draw_order, handle_of(self, i))
  }
}

// Rects, clips and lines from reference units to window pixels.
@(private = "file")
to_window :: proc(self: ^UI) {
  s := self.frame.scale
  for i in self.topo {
    self.rects[i] = ui.to_window(self.rects[i], self.frame)
    self.clips[i] = ui.to_window(self.clips[i], self.frame)
    size := text_size(self, &self.nodes[i]) * s
    for &line in self.lines[self.line_ranges[i][0]:][:self.line_ranges[i][1]] {
      line.pos *= s
      line.width *= s
      line.size = size
    }
  }
}


// `text` as it is drawn: a secret node shows one `*` per byte, so byte offsets still line up.
@(private)
shown :: proc(nd: ^Node, text: string) -> string {
  if !nd.secret do return text
  b := make([]u8, len(text), context.temp_allocator)
  for &c in b do c = '*'
  return string(b)
}
