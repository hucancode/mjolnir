package ui

import "core:math"

// A shape is a rect the overlay shader paints procedurally, without a texture: a stack of
// border layers from the edge inwards, a fill inside them, optionally a gauge over the fill and
// grid dividers that repeat the border stack between cells. Every part is a Paint: a colour or a
// gradient, which can be bevelled to look raised or sunk. Lengths are in the shape's units
// (`scale` window units each, ux's reference pixels); widths round to whole framebuffer pixels,
// at least one, so thin borders stay crisp at any scale.
//
// A fragment's depth is its distance inwards from the nearest edge, where a grid divider counts
// as an edge on both its sides: it picks the layer whose band holds it, else the fill. Dividers
// and the frame meet without seams because they share the one depth.

// MAX_LAYERS is how many border layers a shape stacks.
MAX_LAYERS :: 6

// MAX_LINES is how many grid dividers (columns and rows together) a shape draws.
MAX_LINES :: 64

PaintKind :: enum u8 {
  NONE,
  // `a`
  SOLID,
  // `a` to `b` along `axis`
  GRADIENT,
}

// GradientAxis is where a gradient runs from `a` to `b`.
GradientAxis :: enum u8 {
  // top to bottom
  VERTICAL,
  // left to right
  HORIZONTAL,
  // a layer: its outer edge to its inner; the fill: its edge to its spine, round like a pill (no corner creases)
  DEPTH,
  // the middle to the corners
  RADIAL,
}

// Paint is how a part of a shape is coloured. Colours are sRGB, as authored.
Paint :: struct {
  kind:  PaintKind,
  axis:  GradientAxis,
  a, b:  [4]u8,
  // GRADIENT: past `split` (0..1 along the axis; 0 = none) it breaks to `c` running to `d`: a
  // hard edge, as the gloss of a glass bar (a pale top half, a deep bottom half)
  c, d:  [4]u8,
  split: f32,
  // the light from the top-left: > 0 raised, < 0 sunk. A layer slopes across its band (its
  // outer side faces out); about 0..1
  bevel: f32,
}

// Layer is one ring of the border, `width` units thick. The thickest (the middle one of a tie)
// is the border's core: a grid divider's core runs into the frame's and joins it.
Layer :: struct {
  width: f32,
  paint: Paint,
}

// Gauge fills the inside of the border up to `value` (0..1) with `paint` and on to `ghost` with
// `ghost_paint` (what was just lost), leaving the shape's fill beyond.
Gauge :: struct {
  paint:       Paint,
  ghost_paint: Paint,
  value:       f32,
  ghost:       f32,
  // bottom to top, else left to right
  vertical:    bool,
}

// FrameSegment is a part of the border: a side, or a corner `corner` units along both its arms.
FrameSegment :: enum u8 {
  TOP,
  RIGHT,
  BOTTOM,
  LEFT,
  TOP_LEFT,
  TOP_RIGHT,
  BOTTOM_RIGHT,
  BOTTOM_LEFT,
}

FrameSegments :: bit_set[FrameSegment;u8]

// Frame styles as the segments they hide: the fill shows there instead.
FRAME_FULL :: FrameSegments{}
FRAME_NONE :: ~FrameSegments{}
FRAME_SIDES :: FrameSegments{.TOP, .RIGHT, .BOTTOM, .LEFT}
FRAME_CORNERS :: FRAME_SIDES
FRAME_CORNERS_TL_BR :: FRAME_SIDES + {.TOP_RIGHT, .BOTTOM_LEFT}
FRAME_CORNERS_TR_BL :: FRAME_SIDES + {.TOP_LEFT, .BOTTOM_RIGHT}
FRAME_TOP_BOTTOM :: FrameSegments{.LEFT, .RIGHT}
FRAME_LEFT_RIGHT :: FrameSegments{.TOP, .BOTTOM}

// Shape is the look of a procedural rect.
Shape :: struct {
  // outside in; a zero width ends the stack
  layers:  [MAX_LAYERS]Layer,
  fill:    Paint,
  gauge:   Gauge,
  // corner radius in units; the outer edge is antialiased
  radius:  f32,
  // a raised (> 0) or sunk (< 0) band this many units wide along the outer edge, over all
  emboss:  f32,
  // the border segments not drawn, and how long a corner's arms are
  hide:    FrameSegments,
  corner:  f32,
  // grid dividers' width in units; 0 = twice the border minus its innermost layer, which then
  // fills the divider's middle
  divider: f32,
  // units its dividers run on past each side of the rect (left, top, right, bottom), into a neighbour's frame or
  // divider, to join it as crossing dividers do (the deeper of the two shows): a grid nested in another's cell meets
  // its lines seamlessly. Run them on to where the neighbour's core starts.
  bleed:   [4]f32,
  // a shadow cast inward from the border's inner edge over the fill (a sunk well); alpha 0: none
  shadow:  Shadow,
}

// Shadow: an inner shadow, as CSS's inset box-shadow: `color`, fading out over `blur` units from the inner edge, its
// edge moved by `offset` units (positive x, y: the shadow lies along the top and left, as under a top-left light).
Shadow :: struct {
  color:  [4]u8,
  blur:   f32,
  offset: [2]f32,
}

// border_width is how many units the shape's layers take together.
border_width :: proc(s: Shape) -> f32 {
  w: f32
  for l in s.layers {
    if l.width <= 0 do break
    w += l.width
  }
  return w
}

// shape draws `s` over `r`, `scale` window units a shape unit (0 = 1), with grid dividers at
// `columns` (x) and `rows` (y): their centres, in units from the rect's top-left, and every
// colour times `tint`. Shapes draw with no texture, so they join the batch of solid rects around
// them.
shape :: proc(self: ^Canvas, r: Rect, s: Shape, scale: f32 = 1, columns: []f32 = nil, rows: []f32 = nil, tint := WHITE) {
  p0, p1 := snap(self, r.pos), snap(self, r.pos + r.size)
  if p1.x <= p0.x || p1.y <= p0.y do return
  unit := scale if scale > 0 else 1
  size := (p1 - p0) / unit
  index := shape_pack(self, s, size, unit * dpi_of(self), columns, rows)
  b := batch(self, 0, false)
  base := b.vertex_count
  // a bleed grows the quad; its uv runs past 0..size there, which the shader reads as outside the rect
  lo := [2]f32{max(s.bleed[0], 0), max(s.bleed[1], 0)}
  hi := [2]f32{max(s.bleed[2], 0), max(s.bleed[3], 0)}
  q0, q1 := p0 - lo * unit, p1 + hi * unit
  u0, u1 := -lo, size + hi
  append(
    &self.vertices,
    Vertex2D{pos = q0, uv = u0, color = tint, shape = index},
    Vertex2D{pos = {q1.x, q0.y}, uv = {u1.x, u0.y}, color = tint, shape = index},
    Vertex2D{pos = q1, uv = u1, color = tint, shape = index},
    Vertex2D{pos = {q0.x, q1.y}, uv = {u0.x, u1.y}, color = tint, shape = index},
  )
  append(&self.indices, base, base + 1, base + 2, base, base + 2, base + 3)
  b.vertex_count += 4
  b.index_count += 6
}

// shapes returns the canvas's packed shape records: a vertex's `shape` - 1 is the index of its
// record's first word here (0 = no shape). The layout is SHAPE_* below, mirrored by ui_shape.slang;
// a `shape` with GLYPH_STROKE set names a one-word glyph stroke record instead (canvas.odin).
shapes :: proc(self: ^Canvas) -> [][4]u32 {
  return self.shape_words[:]
}

// The words of a record, then its dividers (columns, then rows, four to a word).
SHAPE_HEAD :: 0 // size.x, size.y, framebuffer pixels per unit, radius
SHAPE_BITS :: 1 // layer count | gauge 1<<4 | vertical 1<<5 | core layer <<7 | hide <<16; corner, emboss, divider
SHAPE_WIDTHS :: 2 // the layers' widths, two words
SHAPE_GAUGE :: 4 // value, ghost, (unused), columns | rows << 8
PAINT_WORDS :: 2 // a, b, kind | axis << 8, bevel; c, d, split, (unused)
SHAPE_FILL :: 5
SHAPE_GAUGE_PAINT :: SHAPE_FILL + PAINT_WORDS
SHAPE_LAYERS :: SHAPE_GAUGE_PAINT + PAINT_WORDS
SHAPE_GHOST_PAINT :: SHAPE_LAYERS + PAINT_WORDS * MAX_LAYERS
SHAPE_SHADOW :: SHAPE_GHOST_PAINT + PAINT_WORDS // colour, blur, offset.x, offset.y
SHAPE_WORDS :: SHAPE_SHADOW + 1

@(private)
shape_pack :: proc(self: ^Canvas, s: Shape, size: [2]f32, pixels_per_unit: f32, columns, rows: []f32) -> u32 {
  f :: proc(x: f32) -> u32 {return transmute(u32)x}
  rgba :: proc(c: [4]u8) -> u32 {return transmute(u32)c}
  paint :: proc(p: Paint) -> [PAINT_WORDS][4]u32 {
    return {{rgba(p.a), rgba(p.b), u32(p.kind) | u32(p.axis) << 8, f(p.bevel)}, {rgba(p.c), rgba(p.d), f(math.saturate(p.split)), 0}}
  }
  put :: proc(words: [][4]u32, at: int, p: [PAINT_WORDS][4]u32) {for w, i in p do words[at + i] = w}
  ncol := min(len(columns), MAX_LINES)
  nrow := min(len(rows), MAX_LINES - ncol)
  layers: u32
  widths: [8]u32
  for l, i in s.layers {
    if l.width <= 0 do break
    widths[i] = f(l.width)
    layers += 1
  }
  // the core: the thickest layer, the one nearest the middle of a tie
  core: u32
  for i in 0 ..< layers {
    wi, wc := s.layers[i].width, s.layers[core].width
    mid := f32(layers - 1) / 2
    if wi > wc || (wi == wc && abs(f32(i) - mid) < abs(f32(core) - mid)) do core = i
  }
  bits := layers | core << 7 | u32(transmute(u8)s.hide) << 16
  if s.gauge.paint.kind != .NONE do bits |= 1 << 4
  if s.gauge.vertical do bits |= 1 << 5
  index := u32(len(self.shape_words)) + 1
  words: [SHAPE_WORDS][4]u32
  words[SHAPE_HEAD] = {f(size.x), f(size.y), f(pixels_per_unit), f(max(s.radius, 0))}
  words[SHAPE_BITS] = {bits, f(max(s.corner, 0)), f(s.emboss), f(max(s.divider, 0))}
  words[SHAPE_WIDTHS] = {widths[0], widths[1], widths[2], widths[3]}
  words[SHAPE_WIDTHS + 1] = {widths[4], widths[5], 0, 0}
  words[SHAPE_GAUGE] = {f(math.saturate(s.gauge.value)), f(math.saturate(s.gauge.ghost)), 0, u32(ncol) | u32(nrow) << 8}
  put(words[:], SHAPE_FILL, paint(s.fill))
  put(words[:], SHAPE_GAUGE_PAINT, paint(s.gauge.paint))
  put(words[:], SHAPE_GHOST_PAINT, paint(s.gauge.ghost_paint))
  for i in 0 ..< int(layers) do put(words[:], SHAPE_LAYERS + PAINT_WORDS * i, paint(s.layers[i].paint))
  words[SHAPE_SHADOW] = {rgba(s.shadow.color), f(max(s.shadow.blur, 0)), f(s.shadow.offset.x), f(s.shadow.offset.y)}
  append(&self.shape_words, ..words[:])
  lines: [4]u32
  n := 0
  for x in columns[:ncol] {
    lines[n % 4] = f(x)
    n += 1
    if n % 4 == 0 do append(&self.shape_words, lines)
  }
  for y in rows[:nrow] {
    lines[n % 4] = f(y)
    n += 1
    if n % 4 == 0 do append(&self.shape_words, lines)
  }
  if n % 4 != 0 do append(&self.shape_words, lines)
  return index
}
