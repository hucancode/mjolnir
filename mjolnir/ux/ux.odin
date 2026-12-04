package ux

import "../containers"
import "../input"
import "../ui"
import "core:strings"

// NodeHandle identifies a UI node; stale after node_destroy.
NodeHandle :: distinct containers.Handle

// Direction is the axis a node's flow children are placed along.
Direction :: enum u8 {
  ROW, // children flow along x
  COLUMN, // children flow along y
}

// SizeKind says how a Size is resolved.
SizeKind :: enum u8 {
  FIT, // wraps the content: flow children, text, padding
  FIXED, // `value` pixels
  GROW, // shares the parent's free space by weight `value` (0 counts as 1), at least FIT
  PERCENT, // `value` (0..1) of the parent's content box
}

// Size is one axis of a node's size: a kind and its value.
Size :: struct {
  kind:  SizeKind,
  value: f32,
}

// fixed is a node size of w by h reference units.
fixed :: proc(w, h: f32) -> [2]Size {
  return {{.FIXED, w}, {.FIXED, h}}
}

// grow is a Size sharing the parent's free space by `weight` (0 counts as 1).
grow :: proc(weight: f32 = 0) -> Size {
  return {.GROW, weight}
}

// percent is a Size of `fraction` (0..1) of the parent's content box.
percent :: proc(fraction: f32) -> Size {
  return {.PERCENT, fraction}
}

// Align places content within a box on one axis.
Align :: enum u8 {
  START,
  CENTER,
  END,
}

// Position says whether a node takes part in its parent's flow. A root is always ABSOLUTE in
// the window.
Position :: enum u8 {
  FLOW, // placed after the previous flow sibling
  ABSOLUTE, // placed by anchor and offset in the parent's rect
}

// Node is one UI node. The application sets its layout inputs, its looks and its behaviour; ux
// writes its rect, clip, text lines and mesh on update, its text while it is edited, `active`
// when it toggles, `anchor` and `offset` when it is dragged and `order` when it is raised.
Node :: struct {
  // the node this one sits in; none for a root, which sits in the window
  parent:      NodeHandle,
  size:        [2]Size,
  padding:     [4]f32, // left, top, right, bottom
  gap:         f32, // between flow children (and between a grid's columns and rows)
  direction:   Direction,
  // more than 0 makes the node a grid: its flow children fill rows of this many columns, left to right then down.
  // A column is as wide as its widest child (a GROW child makes its column share what the grid leaves, by
  // weight), a row as high as its highest; `align` places a smaller child in its cell. Children of one column
  // line up whatever their rows hold: a form is a grid of two columns, labels then fields.
  columns:     u16,
  // where the flow children (and text lines) sit in the content box, per axis
  align:       [2]Align,
  position:    Position,
  // ABSOLUTE and roots: the point at `anchor` (0..1 of each size) of this node sits on the same
  // point of the parent's rect (a root's is the window); {1, 0} pins the top-right corners
  anchor:      [2]f32,
  // added to the placed position, flow or absolute
  offset:      [2]f32,
  // its text and children are clipped to its rect
  clip:        bool,
  // its text and children shift by -scroll
  scroll:      [2]f32,
  hidden:      bool, // hides the subtree
  // added to the parent's z; higher draws and picks on top
  z:           i32,
  // sibling flow order, ascending; node_create gives each node the next value
  order:       i32,
  // hovered, pressed and clicked with its subtree (see update_input)
  interactive: bool,
  // takes keyboard focus when pressed
  focusable:   bool,
  // content, drawn in the style's color: one line of text, or wrapped lines when `wrap`
  text:        string, // owned; change it with set_text
  font_size:   f32, // reference units; 0 takes UI.font_size
  // the font its text is measured and drawn in (font.id) among the fonts update is given; 0, or one
  // not given, takes the first
  font:        u32,
  wrap:        bool,
  // a line wider than the content box ends in ELLIPSIS (lines that do not wrap)
  truncate:    bool,
  // focused, its text is typed into: one line, with a caret and a selection (see update_input)
  editable:    bool,
  // its text is drawn as one `*` per byte and cannot be copied (a password)
  secret:      bool,
  // Looks, after every layout input: changing only these repaints without a layout.
  // how it is drawn, in the look of its interaction (Interaction)
  style:       StyleHandle,
  // drawn in its ACTIVE look (a selected tab, a checked box), and so is its subtree
  active:      bool,
  // a style shape's gauge (ui.Gauge): filled to `value`, then to `ghost` in its ghost colour (0..1)
  value:       f32,
  ghost:       f32,
  // multiplies every color the node and its subtree draw (fade a toast out with its alpha, dim
  // a disabled slot); zero is none
  tint:        [4]u8,
  // content: a texture the renderer knows (render.TextureHandle) drawn over the fill and skin,
  // stretched over the rect, in the style's color; 0 is none. Frame it with a Style.skin instead.
  image:       u32,
  // the texture coordinates of the image's top-left, top-right, bottom-right and bottom-left
  // corners (a sheet's cell, a turned atlas entry); zero shows all of it
  image_uv:    [4][2]f32,
  // the image is sampled bilinearly (icons scaled up or down), else nearest (pixel art)
  smooth:      bool,
  // the application draws over it at layer(h): the nodes after it draw over that drawing
  overlay:     bool,
  // Behaviour, handled by update_input.
  // a click flips `active` (a check box, a toggle button)
  toggle:      bool,
  // a click makes it `active` and its exclusive siblings not (a tab, a radio option; select)
  exclusive:   bool,
  // a press inside raises it (raise), as a window comes to the front
  front:       bool,
  // dragging this node moves that one (move): a title bar its window, a slider knob itself
  drags:       NodeHandle,
  // a click hides that one (a close button its window)
  hides:       NodeHandle,
}

// Interaction picks a node's look in its StyleSet. A node that is not interactive takes the
// interaction of the node it sits in, so a label looks hovered with its button.
Interaction :: enum u8 {
  NORMAL,
  HOVERED, // the cursor is over it (hovered)
  PRESSED, // held down (pressed)
  ACTIVE, // Node.active, unless the node itself is pressed
}

// Style is one look: a fill, a procedural shape over it (ui.Shape, in reference units), a skin
// over that (a nine-patch image, its texels in reference units times Skin.scale), a border inside
// the rect, and the color the content (text, image, caret) is drawn in.
Style :: struct {
  fill:         [4]u8, // alpha 0 fills nothing
  // drawn when it has a layer or a fill; its gauge shows the node's value and ghost
  shape:        ui.Shape,
  // a grid node's shape draws dividers between its columns and rows, in the middle of its gap
  dividers:     bool,
  skin:         ui.Skin, // image 0 is none
  // a grid node's dividers in a texture, over the shape and skin (with or without `dividers`): each
  // column divider gets `column_skin`, as wide as its texels (times Skin.scale), centred on the
  // divider and stretched down the node's height; each row divider `row_skin`, as high, across its
  // width. Both run on into Shape.bleed; their end cuts (Skin.border) lie over the frame
  column_skin:  ui.Skin,
  row_skin:     ui.Skin,
  border:       f32, // width in reference units
  border_color: [4]u8,
  color:        [4]u8, // text color, image tint
  // text outline: `stroke` reference units out, in `stroke_color` (ui.text); 0 is none
  stroke:       f32,
  stroke_color: [4]u8,
}

// StyleSet is a style's look per interaction.
StyleSet :: [Interaction]Style

// StyleHandle names a StyleSet in UI.styles; style_create adds one. 0 is the default style: no
// fill, content in white.
StyleHandle :: distinct u32

// Rect is an axis-aligned rectangle: top-left `pos` and `size`.
Rect :: ui.Rect

// Line is one laid-out line of a text node: text[start:end], followed by ELLIPSIS when
// `ellipsis` (a truncated line), `width` wide in all, its top-left at `pos`, to draw at font size
// `size`, all in window pixels.
Line :: struct {
  start, end: int,
  pos:        [2]f32,
  width:      f32,
  size:       f32,
  ellipsis:   bool,
}

// ELLIPSIS ends a truncated line (Node.truncate).
ELLIPSIS :: "..."

// UI is a node tree with its layout, mesh and input state. Set up with init, free with shutdown.
UI :: struct {
  // the frame nodes are laid out in, fitted to the window by update; shrink it to magnify
  // everything (a UI scale)
  reference:  [2]f32,
  // the font size of text nodes that give none, in reference units
  font_size:  f32,
  // the looks nodes name by Node.style; edit them in place to restyle every node using one
  styles:     [dynamic]StyleSet,
  // shown nodes, back to front: what is drawn, in order
  draw_order: [dynamic]NodeHandle,
  // the styles the widget procs (button, window, ...) give their nodes; init fills it with a
  // plain look, restyle it in place or point it at your own styles
  theme:      Theme,
  using _:    UI_State,
}

@(private)
UI_State :: struct {
  // indexed by NodeHandle.index; slots says which are live
  nodes:        []Node,
  frame:        ui.Frame, // the reference fitted to the window
  dpi:          f32, // framebuffer pixels per window unit
  slots:        containers.Slots,
  next_order:   i32,
  rects:        [dynamic]Rect,
  clips:        [dynamic]Rect, // where the node is visible
  line_ranges:  [dynamic][2]int, // the node's lines in `lines`
  lines:        [dynamic]Line,
  hovered:      NodeHandle, // interactive-or-within node under the cursor
  pressed:      NodeHandle, // node pressed on, until every button releases
  clicked:      NodeHandle, // node released on this tick, the one pressed
  click_button: input.MouseButton, // the button that clicked it
  dropped:      [2]NodeHandle, // the node pressed and the one under the left release this tick
  focused:      NodeHandle, // focusable node last pressed
  topo:         [dynamic]u32, // node indices, parents before children
  children:     [dynamic]u32, // CSR child lists in flow order
  child_first:  [dynamic]u32,
  child_count:  [dynamic]u32,
  fit:          [dynamic][2]f32, // content size per axis
  shown:        [dynamic]bool,
  depth_z:      [dynamic]i32,
  interaction:  [dynamic]Interaction,
  // every shown node's fill, skin, image, border and glyphs, in draw order
  canvas:       ui.Canvas,
  layers:       [dynamic]i32, // the z right over each node (layer)
  // a grid node's divider centres, in reference units from its top-left: dividers[i] is its
  // range (first, columns, rows) in divider_offsets
  dividers:        [dynamic][3]u32,
  divider_offsets: [dynamic]f32,
  // the focused text: caret and the other end of the selection, byte offsets; a press on it to
  // place the caret at `cursor` once laid out (extending the selection with shift)
  caret, mark:  int,
  text_press:   enum u8 {
    NONE,
    PLACE,
    EXTEND,
  },
  cursor:       [2]f32,
  dragging:     NodeHandle, // the node a drags press moves
  changed:      NodeHandle, // edited, toggled or dragged this tick
  submitted:    NodeHandle, // Enter in it this tick
  copied:       string, // owned
  // what the last update saw, to tell what changed since: nodes and styles as they were, the
  // input state painted, the default font size laid out with
  dirty:        bool, // a node was created or destroyed, or its text set
  last_nodes:   [dynamic]Node,
  last_styles:  [dynamic]StyleSet,
  last_hovered: NodeHandle,
  last_pressed: NodeHandle,
  last_focused: NodeHandle,
  last_caret:   [2]int,
  last_font:    f32,
}

// init prepares `self` to hold up to `max_nodes` nodes, laid out in `reference`, a frame of
// your choosing that layout fits to the window, with text `font_size` big unless a node says.
init :: proc(self: ^UI, reference := [2]f32{1024, 768}, max_nodes: u32 = 4096, font_size: f32 = 16) {
  self.reference = reference
  self.font_size = font_size
  containers.slots_init(&self.slots, max_nodes)
  self.nodes = make([]Node, max_nodes)
  style_create(self, {color = {255, 255, 255, 255}})
  self.theme = theme_create(self)
  self.dirty = true
}

// style_create adds a look per interaction, for nodes to name by Node.style: hovered defaults
// to normal, pressed to hovered, active to normal.
style_create :: proc(self: ^UI, normal: Style, hovered: Maybe(Style) = nil, pressed: Maybe(Style) = nil, active: Maybe(Style) = nil) -> StyleHandle {
  hover := hovered.? or_else normal
  append(&self.styles, StyleSet{.NORMAL = normal, .HOVERED = hover, .PRESSED = pressed.? or_else hover, .ACTIVE = active.? or_else normal})
  return StyleHandle(len(self.styles) - 1)
}

// shutdown frees everything `self` owns.
shutdown :: proc(self: ^UI) {
  c: u32
  for i in containers.slots_next(&self.slots, &c) do delete(self.nodes[i].text)
  containers.slots_destroy(&self.slots)
  delete(self.nodes)
  delete(self.rects)
  delete(self.clips)
  delete(self.line_ranges)
  delete(self.lines)
  delete(self.draw_order)
  delete(self.topo)
  delete(self.children)
  delete(self.child_first)
  delete(self.child_count)
  delete(self.fit)
  delete(self.shown)
  delete(self.depth_z)
  delete(self.interaction)
  delete(self.styles)
  ui.destroy(&self.canvas)
  delete(self.layers)
  delete(self.dividers)
  delete(self.divider_offsets)
  delete(self.copied)
  delete(self.last_nodes)
  delete(self.last_styles)
  self^ = {}
}

// node_create adds `n`; its text is copied and its order is the next one. Laid out by the
// next update.
node_create :: proc(self: ^UI, n: Node) -> (handle: NodeHandle, ok: bool) #optional_ok {
  index := containers.slots_alloc(&self.slots) or_return
  handle = NodeHandle(containers.slots_handle(&self.slots, index))
  slot := &self.nodes[index]
  slot^ = n
  slot.text = strings.clone(n.text)
  slot.order = self.next_order
  self.next_order += 1
  self.dirty = true
  return handle, true
}

// node_destroy removes a node and its subtree.
node_destroy :: proc(self: ^UI, handle: NodeHandle) {
  if _, ok := node(self, handle); !ok do return
  // per index: 1 in the subtree, -1 not, 2 on the walk, 0 not known yet; a walk up the parents
  // settles a chain (one met twice is a parent cycle, outside any subtree)
  in_subtree := make([]i8, self.slots.high_water, context.temp_allocator)
  in_subtree[handle.index] = 1
  chain := make([dynamic]u32, context.temp_allocator)
  c: u32
  for i in containers.slots_next(&self.slots, &c) {
    clear(&chain)
    j := i
    for in_subtree[j] == 0 {
      append(&chain, j)
      in_subtree[j] = 2
      parent := self.nodes[j].parent
      if _, live := node(self, parent); !live do break
      j = parent.index
    }
    // a walk ending on itself reached a root (or a cycle): outside the subtree
    settled := in_subtree[j] if in_subtree[j] != 2 else -1
    for k in chain do in_subtree[k] = settled
  }
  self.dirty = true
  for doomed, i in in_subtree do if doomed == 1 {
    delete(self.nodes[i].text)
    containers.slots_free(&self.slots, u32(i))
  }
}

// node returns the node behind `handle`, to edit in place; false when stale. Change text
// with set_text. The next update sees what changed: writing the same values costs nothing.
node :: #force_inline proc(self: ^UI, handle: NodeHandle) -> (^Node, bool) #optional_ok {
  if !containers.slots_valid(&self.slots, handle) do return nil, false
  return &self.nodes[handle.index], true
}

@(private)
handle_of :: #force_inline proc(self: ^UI, index: u32) -> NodeHandle {
  return NodeHandle(containers.slots_handle(&self.slots, index))
}

// set_text replaces a node's text with a copy of `text`; the same text changes nothing, so
// setting it every tick costs no update. A focused text keeps its caret, within the new text.
set_text :: proc(self: ^UI, handle: NodeHandle, text: string) {
  n, ok := node(self, handle)
  if !ok || n.text == text do return
  delete(n.text)
  n.text = strings.clone(text)
  self.dirty = true
  if handle == self.focused {
    self.caret, self.mark = min(self.caret, len(text)), min(self.mark, len(text))
  }
}

// raise draws a node and its subtree above its siblings of the same z (a window clicked to the
// front) and makes it last in their flow order. Laid out by the next update.
raise :: proc(self: ^UI, handle: NodeHandle) {
  n, ok := node(self, handle)
  if !ok do return
  n.order = self.next_order
  self.next_order += 1
}

// move shifts a node by `delta` window pixels (input.State.mouse_delta; Node.drags does it for
// you), stopping at the edges of its parent's rect, a root's being the window, as of the last
// update. A FLOW node's offset changes; an ABSOLUTE node or a root is re-anchored where it lands,
// offset zero, so it keeps its place as the parent resizes and its anchor reads as how far along
// it is (a slider knob's value). A node larger than its parent keeps its top-left inside. A zero
// delta pulls back a node the window shrank past.
move :: proc(self: ^UI, handle: NodeHandle, delta: [2]f32) {
  n, ok := node(self, handle)
  if !ok || !laid_out(self, handle) || self.frame.scale <= 0 do return
  r := self.rects[handle.index]
  bounds := Rect{{}, self.frame.size * self.frame.scale}
  p := n.parent
  if laid_out(self, p) do bounds = self.rects[p.index]
  target := r.pos + delta
  for axis in 0 ..< 2 {
    target[axis] = max(min(target[axis], bounds.pos[axis] + bounds.size[axis] - r.size[axis]), bounds.pos[axis])
  }
  if n.position == .FLOW && laid_out(self, p) {
    n.offset += (target - r.pos) / self.frame.scale
    return
  }
  for axis in 0 ..< 2 {
    // no room: the anchor places it the same anywhere; less: top-left inside
    room := bounds.size[axis] - r.size[axis]
    if room > 0 do n.anchor[axis] = (target[axis] - bounds.pos[axis]) / room
    else if room < 0 do n.anchor[axis] = 0
  }
  n.offset = {}
}

// rect returns the laid-out rect of a live node in window pixels; zero before its first update
// or for a stale handle.
rect :: proc(self: ^UI, handle: NodeHandle) -> Rect {
  if !laid_out(self, handle) do return {}
  return self.rects[handle.index]
}

// clip returns the region where a node is visible; zero before its first update or for a
// stale handle.
clip :: proc(self: ^UI, handle: NodeHandle) -> Rect {
  if !laid_out(self, handle) do return {}
  return self.clips[handle.index]
}

// max_scroll returns how far a node's content scrolls (Node.scroll) before it runs out, per
// axis, as of the last update: how much the content outgrows the node, in reference units.
max_scroll :: proc(self: ^UI, handle: NodeHandle) -> [2]f32 {
  if !laid_out(self, handle) || self.frame.scale <= 0 do return {}
  i := handle.index
  overflow := self.fit[i] - self.rects[i].size / self.frame.scale
  return {max(overflow.x, 0), max(overflow.y, 0)}
}

// lines returns the laid-out text lines of a node; none for a stale handle.
lines :: proc(self: ^UI, handle: NodeHandle) -> []Line {
  if !laid_out(self, handle) do return nil
  r := self.line_ranges[handle.index]
  return self.lines[r[0]:][:r[1]]
}

// A live node the last update covered.
@(private = "file")
laid_out :: proc(self: ^UI, handle: NodeHandle) -> bool {
  return containers.slots_valid(&self.slots, handle) && int(handle.index) < len(self.rects)
}

// look returns the style a node was painted in by the last update: its style's look for its
// interaction. For drawing the nodes another way than the mesh.
look :: proc(self: ^UI, handle: NodeHandle) -> Style {
  n, ok := node(self, handle)
  if !ok || int(handle.index) >= len(self.interaction) || int(n.style) >= len(self.styles) do return {}
  return self.styles[n.style][self.interaction[handle.index]]
}

// canvas returns what the last update painted, in window pixels snapped to framebuffer pixels,
// at z 0 and up (layer): stage it with your own canvases (render.stage_overlay).
canvas :: proc(self: ^UI) -> ^ui.Canvas {
  return &self.canvas
}

// layer returns the z right over a node as of the last update: what the application draws there
// covers the node and every node drawn before it, up to the next `overlay` node after it, which
// draws on top (set `overlay` on the node to put all later nodes over the drawing). 0 for a
// stale or hidden node.
layer :: proc(self: ^UI, handle: NodeHandle) -> i32 {
  if !laid_out(self, handle) || int(handle.index) >= len(self.layers) do return 0
  return self.layers[handle.index]
}

// to_reference maps a window point (input.State.cursor) or movement (mouse_delta) into the
// reference frame of the last update, the one root offsets are in.
to_reference :: proc(self: ^UI, p: [2]f32) -> [2]f32 {
  if self.frame.scale <= 0 do return p
  return ui.to_reference(p, self.frame)
}

// place puts a root's top-left at the window point `at` (a tooltip by the cursor, a popup by its
// button), pulled back inside the window as of the last update.
place :: proc(self: ^UI, handle: NodeHandle, at: [2]f32) {
  n, ok := node(self, handle)
  if !ok || self.frame.scale <= 0 do return
  size := rect(self, handle).size
  window := self.frame.size * self.frame.scale
  p := [2]f32{max(min(at.x, window.x - size.x), 0), max(min(at.y, window.y - size.y), 0)}
  n.anchor, n.offset = {}, p / self.frame.scale
}

// Side is a side of a rect.
Side :: enum u8 {
  TOP,
  RIGHT,
  BOTTOM,
  LEFT,
}

// place_near puts a root beside the window rect `target` (a hovered node's rect): `gap` reference
// units off its `side`, centred along it; on the opposite side when the window has no room there,
// then pulled back inside the window (place), as of the last update. A tooltip over its slot, a
// popup under its button.
place_near :: proc(self: ^UI, handle: NodeHandle, target: Rect, side := Side.TOP, gap: f32 = 8) {
  if _, ok := node(self, handle); !ok || self.frame.scale <= 0 do return
  size := rect(self, handle).size
  window := self.frame.size * self.frame.scale
  g := gap * self.frame.scale
  lo, hi := target.pos, target.pos + target.size
  at := lo + (target.size - size) / 2
  switch side {
  case .TOP, .BOTTOM:
    above, below := lo.y - g - size.y, hi.y + g
    fits_above, fits_below := above >= 0, below + size.y <= window.y
    at.y = above if side == .TOP else below
    if side == .TOP && !fits_above && fits_below do at.y = below
    if side == .BOTTOM && !fits_below && fits_above do at.y = above
  case .LEFT, .RIGHT:
    left, right := lo.x - g - size.x, hi.x + g
    fits_left, fits_right := left >= 0, right + size.x <= window.x
    at.x = left if side == .LEFT else right
    if side == .LEFT && !fits_left && fits_right do at.x = right
    if side == .RIGHT && !fits_right && fits_left do at.x = left
  }
  place(self, handle, at)
}

// within reports whether `handle` is `h` or one of its ancestors; false for none.
@(private)
within :: proc(self: ^UI, h, handle: NodeHandle) -> bool {
  if handle == {} do return false
  h := h
  for {
    if h == handle do return true
    n := node(self, h) or_return
    h = n.parent
  }
}

// destroy removes a node, as node_destroy does.
destroy :: proc {
  node_destroy,
}
