#+build !js
#+private file
package ui

import "../font"
import "core:testing"

TEST_FONT :: #load("../../assets/Outfit-Regular.ttf")

// The skin used below: a 50 x 50 texel region, cut 10 texels in on every side, so its middle is
// 30 texels long.
SKIN :: Skin{image = 7, size = {50, 50}, border = {10, 10, 10, 10}}

// The x of each quad's left edge and the u of its right edge, along the top row.
top_row :: proc(c: ^Canvas) -> (lefts: [dynamic]f32, us: [dynamic]f32) {
	vertices, _, _ := mesh(c)
	for q := 0; q + 3 < len(vertices); q += 4 {
		if vertices[q].pos.y != 0 do continue
		append(&lefts, vertices[q].pos.x)
		append(&us, vertices[q + 1].uv.x)
	}
	return
}

@(test)
test_batches_break_on_texture_z_and_clip :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	rect(&c, {{0, 0}, {10, 10}}, WHITE)
	rect(&c, {{10, 0}, {10, 10}}, WHITE)
	rect(&c, {{0, 0}, {10, 10}}, WHITE, texture = 3)
	c.z = 2
	rect(&c, {{0, 0}, {10, 10}}, WHITE, texture = 3)
	c.clip = {{0, 0}, {5, 5}}
	rect(&c, {{0, 0}, {10, 10}}, WHITE, texture = 3)
	_, _, batches := mesh(&c)
	testing.expect_value(t, len(batches), 4)
	testing.expect_value(t, batches[0].index_count, 12)
	testing.expect_value(t, batches[2].z, 2)
	testing.expect_value(t, batches[3].clip, Rect{{0, 0}, {5, 5}})
	reset(&c)
	vertices, _, after := mesh(&c)
	testing.expect(t, len(vertices) == 0 && len(after) == 0 && c.z == 0, "reset empties it")
}

@(test)
test_rect_snaps_to_framebuffer_pixels :: proc(t: ^testing.T) {
	c := Canvas{dpi = 2}
	defer destroy(&c)
	rect(&c, {{0.3, 0}, {10, 10}}, WHITE)
	vertices, _, _ := mesh(&c)
	testing.expect_value(t, vertices[0].pos.x, 0.5)
	testing.expect_value(t, vertices[1].pos.x, 10.5)
}

@(test)
test_skin_stretch_keeps_its_corners :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	skin(&c, {{0, 0}, {100, 60}}, SKIN)
	vertices, _, batches := mesh(&c)
	testing.expect_value(t, len(batches), 1)
	testing.expect_value(t, batches[0].texture, 7)
	testing.expect_value(t, batches[0].vertex_count, 9 * 4)
	// the top-left corner: 10 x 10, the region's first fifth
	testing.expect_value(t, vertices[2].pos, [2]f32{10, 10})
	testing.expect_value(t, vertices[2].uv, [2]f32{0.2, 0.2})
	// the middle stretches
	testing.expect_value(t, vertices[4 * 4].pos, [2]f32{10, 10})
	testing.expect_value(t, vertices[4 * 4 + 2].pos, [2]f32{90, 50})
	testing.expect_value(t, vertices[4 * 4 + 2].uv, [2]f32{0.8, 0.8})
}

@(test)
test_skin_scale_and_shrink :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	s := SKIN
	s.scale = 2
	skin(&c, {{0, 0}, {100, 100}}, s)
	vertices, _, _ := mesh(&c)
	testing.expect_value(t, vertices[2].pos, [2]f32{20, 20})
	reset(&c)
	// cuts 40 wide on a 30 wide rect meet in the middle
	skin(&c, {{0, 0}, {30, 100}}, s)
	vertices, _, _ = mesh(&c)
	testing.expect_value(t, vertices[2].pos.x, 15)
}

@(test)
test_skin_repeat_cuts_the_last_tile :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	s := SKIN
	s.mode = {.REPEAT, .STRETCH}
	// a 100 long middle of 30 long tiles: 3 whole and a third
	skin(&c, {{0, 0}, {120, 60}}, s)
	lefts, us := top_row(&c)
	defer delete(lefts)
	defer delete(us)
	testing.expect_value(t, len(lefts), 6)
	testing.expect_value(t, lefts[1], 10)
	testing.expect_value(t, lefts[2], 40)
	testing.expect_value(t, lefts[4], 100)
	testing.expect_value(t, us[3], 0.8)
	testing.expect(t, abs(us[4] - (0.2 + 0.6 / 3)) < 1e-4, "the last tile shows a third of the middle")
}

@(test)
test_skin_round_fits_whole_tiles :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	s := SKIN
	s.mode = {.ROUND, .STRETCH}
	skin(&c, {{0, 0}, {120, 60}}, s)
	lefts, us := top_row(&c)
	defer delete(lefts)
	defer delete(us)
	testing.expect_value(t, len(lefts), 5)
	for u in us[1:4] do testing.expect_value(t, u, 0.8)
	testing.expect(t, abs(lefts[2] - (10 + 100.0 / 3)) < 0.5, "three equal tiles")
}

@(test)
test_skin_without_border_tiles_the_image :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	skin(&c, {{0, 0}, {100, 50}}, Skin{image = 1, size = {40, 50}, mode = {.REPEAT, .STRETCH}})
	_, _, batches := mesh(&c)
	testing.expect_value(t, batches[0].vertex_count, 3 * 4)
}

@(test)
test_text_draws_glyphs_on_the_atlas :: proc(t: ^testing.T) {
	f: font.Font
	font.init(&f, TEST_FONT, {})
	defer font.destroy(&f)
	c := Canvas{dpi = 2}
	defer destroy(&c)
	w := text(&c, &f, "Hi", {10, 10}, 16, WHITE)
	_, _, batches := mesh(&c)
	testing.expect_value(t, len(batches), 1)
	testing.expect_value(t, batches[0].texture, FONT_TEXTURE)
	testing.expect_value(t, batches[0].vertex_count, 2 * 4)
	testing.expect(t, abs(w - font.measure(&f, "Hi", 32) / 2) < 1e-4, "width in window units")
}

@(test)
test_text_stroke_draws_grown_glyphs_under_the_fill :: proc(t: ^testing.T) {
	f: font.Font
	font.init(&f, TEST_FONT, {})
	defer font.destroy(&f)
	c := Canvas{dpi = 2}
	defer destroy(&c)
	text(&c, &f, "Hi", {10, 10}, 16, WHITE, stroke = 1, stroke_color = {1, 2, 3, 4})
	vertices, _, batches := mesh(&c)
	testing.expect_value(t, len(batches), 1)
	testing.expect_value(t, batches[0].texture, FONT_TEXTURE)
	testing.expect_value(t, batches[0].vertex_count, 2 * 2 * 4)
	for v in vertices[:8] {
		testing.expect(t, v.shape & GLYPH_STROKE != 0, "strokes first")
		testing.expect_value(t, v.color, [4]u8{1, 2, 3, 4})
	}
	for v in vertices[8:] do testing.expect_value(t, v.shape, 0)
	// the first glyph's stroke: its fill quad grown by one window unit, uvs by two texels
	s, g := vertices[:4], vertices[8:12]
	testing.expect_value(t, s[0].pos, g[0].pos - 1)
	testing.expect_value(t, s[2].pos, g[2].pos + 1)
	testing.expect_value(t, s[0].uv, g[0].uv - 2)
	testing.expect_value(t, s[2].uv, g[2].uv + 2)
	w := shapes(&c)[(s[0].shape &~ GLYPH_STROKE) - 1]
	testing.expect_value(t, [2]f32{f32(w.x & 0xffff), f32(w.x >> 16)}, g[0].uv)
	testing.expect_value(t, [2]f32{f32(w.y & 0xffff), f32(w.y >> 16)}, g[2].uv)
	testing.expect_value(t, transmute(f32)w.z, 2)
}

// The shape record a vertex names, as words.
shape_record :: proc(c: ^Canvas, v: Vertex2D) -> [][4]u32 {
	return shapes(c)[v.shape - 1:]
}

@(test)
test_shapes_join_solid_batches_and_pack_records :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	rect(&c, {{0, 0}, {10, 10}}, WHITE)
	s := Shape {
		layers = {0 = {width = 1, paint = {kind = .SOLID}}, 1 = {width = 2, paint = {kind = .GRADIENT}}},
		fill = {kind = .GRADIENT},
		gauge = {paint = {kind = .SOLID}, value = 0.25, ghost = 2},
		hide = FRAME_CORNERS,
	}
	shape(&c, {{0, 0}, {40, 20}}, s, scale = 2, columns = {5, 10}, rows = {4})
	shape(&c, {{0, 0}, {8, 8}}, {fill = {kind = .SOLID}})
	vertices, _, batches := mesh(&c)
	testing.expect_value(t, len(batches), 1)
	testing.expect_value(t, len(vertices), 12)
	testing.expect_value(t, vertices[0].shape, 0)
	a, b := vertices[4], vertices[8]
	testing.expect_value(t, a.shape, 1)
	// the first record: its words and one word of three dividers
	testing.expect_value(t, b.shape, u32(SHAPE_WORDS + 1 + 1))
	// uvs are in shape units: 40 x 20 window units at 2 a unit
	testing.expect_value(t, vertices[6].uv, [2]f32{20, 10})
	r := shape_record(&c, a)
	testing.expect_value(t, transmute(f32)r[SHAPE_HEAD].x, 20)
	bits := r[SHAPE_BITS].x
	testing.expect_value(t, bits & 15, 2)
	testing.expect(t, bits & (1 << 4) != 0, "a gauge")
	testing.expect_value(t, (bits >> 16) & 255, u32(transmute(u8)FRAME_CORNERS))
	// the core is the thicker gradient layer
	testing.expect_value(t, (bits >> 7) & 7, 1)
	testing.expect_value(t, r[SHAPE_GAUGE].w & 255, 2)
	testing.expect_value(t, r[SHAPE_GAUGE].w >> 8, 1)
	// the gauge's value and ghost are clamped to 0..1
	testing.expect_value(t, transmute(f32)r[SHAPE_GAUGE].y, 1)
	testing.expect_value(t, transmute(f32)r[SHAPE_WORDS].z, 4)
	testing.expect_value(t, border_width(s), 3)
}

@(test)
test_reset_drops_shapes :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	shape(&c, {{0, 0}, {8, 8}}, {fill = {kind = .SOLID}})
	reset(&c)
	testing.expect_value(t, len(shapes(&c)), 0)
	shape(&c, {{0, 0}, {0, 8}}, {fill = {kind = .SOLID}})
	vertices, _, _ := mesh(&c)
	testing.expect_value(t, len(vertices), 0)
}

@(test)
test_shape_bleed_grows_the_quad_past_its_rect :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	shape(&c, {{10, 10}, {40, 20}}, {fill = {kind = .SOLID}, bleed = {0, 2, 0, 1}}, scale = 2, columns = {10})
	vertices, _, _ := mesh(&c)
	// 2 units (4 window units) above, 1 (2) below; the uv runs past 0..size by as much
	testing.expect_value(t, vertices[0].pos, [2]f32{10, 6})
	testing.expect_value(t, vertices[2].pos, [2]f32{50, 32})
	testing.expect_value(t, vertices[0].uv, [2]f32{0, -2})
	testing.expect_value(t, vertices[2].uv, [2]f32{20, 11})
	// the record's size is still the rect's
	testing.expect_value(t, transmute(f32)shapes(&c)[SHAPE_HEAD].y, 10)
}

@(test)
test_shape_packs_its_inner_shadow :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	shape(&c, {{0, 0}, {20, 20}}, {fill = {kind = .SOLID}, shadow = {color = {0, 0, 0, 200}, blur = 5, offset = {2, 3}}})
	w := shapes(&c)[SHAPE_SHADOW]
	testing.expect_value(t, w.x >> 24, 200)
	testing.expect_value(t, transmute(f32)w.y, 5)
	testing.expect_value(t, transmute(f32)w.w, 3)
}

@(test)
test_shape_dividers_cap_at_max_lines :: proc(t: ^testing.T) {
	c: Canvas
	defer destroy(&c)
	columns := make([]f32, MAX_LINES + 20, context.temp_allocator)
	shape(&c, {{0, 0}, {100, 100}}, {fill = {kind = .SOLID}}, columns = columns, rows = {1, 2})
	w := shapes(&c)[SHAPE_GAUGE].w
	// columns take the budget first; no row fits after them
	testing.expect_value(t, w & 255, MAX_LINES)
	testing.expect_value(t, w >> 8, 0)
}
