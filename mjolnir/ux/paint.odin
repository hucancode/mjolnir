package ux

import "../font"
import "../ui"
import "core:math"

@(private = "file")
WHITE :: [4]u8{255, 255, 255, 255}

// Paints every shown node, back to front, into the canvas in window pixels snapped to the
// framebuffer's (`dpi` of them per window pixel): its fill, its skin, its image, its border, its
// text (with the caret and selection while it is edited), each color times the node's tint and its
// ancestors'. A node's look is its style in its interaction. Nodes draw at z 0, and two higher
// after each `overlay` node, leaving the z between for the application (layer).
@(private)
paint :: proc(self: ^UI, fonts: []^font.Font, dpi: f32) {
  c := &self.canvas
  ui.reset(c)
  c.dpi = dpi
  resize(&self.interaction, len(self.rects))
  resize(&self.layers, len(self.rects))
  tints := make([][4]u8, len(self.rects), context.temp_allocator)
  for i in self.topo {
    nd := &self.nodes[i]
    state := Interaction.NORMAL
    tint := nd.tint if nd.tint != {} else WHITE
    if p := parent_of(self, i); p >= 0 {
      state = self.interaction[p]
      tint = multiply(tints[p], tint)
    }
    if nd.interactive {
      h := handle_of(self, i)
      state = .PRESSED if within(self, self.pressed, h) else .HOVERED if within(self, self.hovered, h) else .NORMAL
    }
    if nd.active && !(nd.interactive && state == .PRESSED) do state = .ACTIVE
    self.interaction[i] = state
    tints[i] = tint
  }
  for h in self.draw_order {
    i := h.index
    nd := &self.nodes[i]
    self.layers[i] = c.z + 1
    clip := self.clips[i]
    r := self.rects[i]
    defer if nd.overlay do c.z += 2
    if clip.size.x <= 0 || clip.size.y <= 0 || !overlaps(r, clip) do continue
    c.clip = clip
    st := self.styles[nd.style][self.interaction[i]] if int(nd.style) < len(self.styles) else {}
    tint := tints[i]
    if st.fill.a > 0 do ui.rect(c, r, multiply(st.fill, tint))
    if st.shape.layers[0].width > 0 || st.shape.fill.kind != .NONE do paint_shape(self, i, r, st, tint)
    if st.skin.image != 0 do ui.skin(c, r, st.skin, tint, self.frame.scale)
    if st.column_skin.image != 0 || st.row_skin.image != 0 do paint_divider_skins(self, i, r, st, tint)
    color := multiply(st.color, tint)
    if nd.image != 0 && color.a > 0 do ui.rect(c, r, color, nd.image, nd.image_uv, nd.smooth)
    if st.border > 0 && st.border_color.a > 0 do ui.border(c, r, st.border * self.frame.scale, multiply(st.border_color, tint))
    f := font.pick(fonts, nd.font)
    if f == nil || color.a == 0 do continue
    if nd.clip do c.clip = ui.intersect(clip, r)
    if h == self.focused && nd.editable do paint_edit(self, h, fonts, color)
    stroke, stroke_color := st.stroke * self.frame.scale, multiply(st.stroke_color, tint)
    for line in lines(self, h) {
      text := shown(nd, nd.text[line.start:line.end])
      w := ui.text(c, f, text, line.pos, line.size, color, stroke = stroke, stroke_color = stroke_color)
      if line.ellipsis do ui.text(c, f, ELLIPSIS, line.pos + {w, 0}, line.size, color, stroke = stroke, stroke_color = stroke_color)
    }
  }
}

// The node's style shape, its gauge at the node's value, its grid's dividers when it asks;
// a tint other than white multiplies it through a vertex colour.
@(private = "file")
paint_shape :: proc(self: ^UI, i: u32, r: Rect, st: Style, tint: [4]u8) {
  nd := &self.nodes[i]
  s := st.shape
  s.gauge.value, s.gauge.ghost = nd.value, max(nd.ghost, nd.value)
  columns, rows: []f32
  if st.dividers do columns, rows = divider_centres(self, i)
  ui.shape(&self.canvas, r, s, self.frame.scale, columns, rows, tint)
}

// A grid node's column and row divider centres, in reference units from its top-left; none for
// another node.
@(private = "file")
divider_centres :: proc(self: ^UI, i: u32) -> (columns, rows: []f32) {
  if int(i) >= len(self.dividers) do return
  g := self.dividers[i]
  return self.divider_offsets[g[0]:][:g[1]], self.divider_offsets[g[0] + g[1]:][:g[2]]
}

// The style's divider skins over a grid node's dividers (Style.column_skin, row_skin).
@(private = "file")
paint_divider_skins :: proc(self: ^UI, i: u32, r: Rect, st: Style, tint: [4]u8) {
  k := self.frame.scale
  b := st.shape.bleed * k // left, top, right, bottom
  columns, rows := divider_centres(self, i)
  if s := st.column_skin; s.image != 0 {
    w := s.size.x * (s.scale if s.scale > 0 else 1) * k
    for x in columns do ui.skin(&self.canvas, {{r.pos.x + x * k - w / 2, r.pos.y - b[1]}, {w, r.size.y + b[1] + b[3]}}, s, tint, k)
  }
  if s := st.row_skin; s.image != 0 {
    h := s.size.y * (s.scale if s.scale > 0 else 1) * k
    for y in rows do ui.skin(&self.canvas, {{r.pos.x - b[0], r.pos.y + y * k - h / 2}, {r.size.x + b[0] + b[2], h}}, s, tint, k)
  }
}

// The selection under the focused text and the caret, in its color.
@(private = "file")
paint_edit :: proc(self: ^UI, h: NodeHandle, fonts: []^font.Font, color: [4]u8) {
  ls := lines(self, h)
  if len(ls) == 0 do return
  line := ls[0]
  c := &self.canvas
  height := font.line_height(font.pick(fonts, self.nodes[h.index].font), line.size)
  lo, hi := min(self.caret, self.mark), max(self.caret, self.mark)
  if lo != hi {
    x0, x1 := caret_x(self, h, fonts, lo), caret_x(self, h, fonts, hi)
    ui.rect(c, {{x0, line.pos.y}, {x1 - x0, height}}, {color.r, color.g, color.b, color.a / 3})
  }
  x := caret_x(self, h, fonts, self.caret)
  ui.rect(c, {{x, line.pos.y}, {max(self.frame.scale, 1 / max(c.dpi, 1)), height}}, color)
}

// The window x of the caret before text[at] on a node's first line, measured as it is drawn.
@(private)
caret_x :: proc(self: ^UI, h: NodeHandle, fonts: []^font.Font, at: int) -> f32 {
  ls := lines(self, h)
  if len(ls) == 0 do return 0
  line := ls[0]
  text := shown(&self.nodes[h.index], self.nodes[h.index].text)
  dpi := self.dpi if self.dpi > 0 else 1
  px := max(math.round(line.size * dpi), 1)
  return line.pos.x + font.measure(font.pick(fonts, self.nodes[h.index].font), text[line.start:clamp(at, line.start, line.end)], px) / dpi
}

// a times b, per channel, 255 being 1.
@(private = "file")
multiply :: proc(a, b: [4]u8) -> [4]u8 {
  return {u8(u32(a.r) * u32(b.r) / 255), u8(u32(a.g) * u32(b.g) / 255), u8(u32(a.b) * u32(b.b) / 255), u8(u32(a.a) * u32(b.a) / 255)}
}

@(private = "file")
overlaps :: proc(a, b: Rect) -> bool {
  return a.pos.x < b.pos.x + b.size.x && b.pos.x < a.pos.x + a.size.x && a.pos.y < b.pos.y + b.size.y && b.pos.y < a.pos.y + a.size.y
}
