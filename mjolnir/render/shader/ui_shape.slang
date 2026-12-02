// Procedural 2D shapes (ui/shape.odin): a fragment of a shape quad finds its depth, in
// framebuffer pixels, inwards from the nearest edge (the rect's, or a grid divider's), which
// picks a border layer or the fill; each is a paint (solid, gradient), optionally bevelled.
// Records are 16-byte words in overlay_shapes, laid out as ui.SHAPE_* says.
// Colours are mixed in sRGB, as authored; the caller makes them linear.
#pragma once

SCENE_BUFFER(uint4, overlay_shapes, 22, 1)

static const uint SHAPE_HEAD = 0;
static const uint SHAPE_BITS = 1;
static const uint SHAPE_WIDTHS = 2;
static const uint SHAPE_GAUGE = 4;
static const uint MAX_LAYERS = 6;
static const uint PAINT_WORDS = 2;
static const uint SHAPE_FILL = 5;
static const uint SHAPE_GAUGE_PAINT = SHAPE_FILL + PAINT_WORDS;
static const uint SHAPE_LAYERS = SHAPE_GAUGE_PAINT + PAINT_WORDS;
static const uint SHAPE_GHOST_PAINT = SHAPE_LAYERS + MAX_LAYERS * PAINT_WORDS;
static const uint SHAPE_SHADOW = SHAPE_GHOST_PAINT + PAINT_WORDS;
static const uint SHAPE_WORDS = SHAPE_SHADOW + 1;

static const uint PAINT_NONE = 0;
static const uint PAINT_SOLID = 1;
static const uint PAINT_GRADIENT = 2;

static const uint AXIS_VERTICAL = 0;
static const uint AXIS_HORIZONTAL = 1;
static const uint AXIS_DEPTH = 2;
static const uint AXIS_RADIAL = 3;

// FrameSegment bits
static const uint SEG_TOP = 1;
static const uint SEG_RIGHT = 2;
static const uint SEG_BOTTOM = 4;
static const uint SEG_LEFT = 8;
static const uint SEG_TOP_LEFT = 16;
static const uint SEG_TOP_RIGHT = 32;
static const uint SEG_BOTTOM_RIGHT = 64;
static const uint SEG_BOTTOM_LEFT = 128;

// the light comes from the top-left
static const float2 LIGHT = float2(-0.70710678, -0.70710678);

float4 shape_rgba(uint c)
{
    return float4(float(c & 255u), float((c >> 8) & 255u), float((c >> 16) & 255u), float(c >> 24)) / 255.0;
}

struct ShapePoint {
    // in units from the rect's top-left
    float2 uv;
    float2 size;
    // 0..1 through the band (a layer) or to the middle (the fill)
    float t_depth;
    // the nearest edge's outward normal; zero where none applies
    float2 normal;
};

// A paint (PAINT_WORDS at `at`) at a point; alpha 0 for NONE.
float4 shape_paint(uint at, ShapePoint p)
{
    uint4 w0 = overlay_shapes[at];
    uint kind = w0.z & 255u;
    uint axis = (w0.z >> 8) & 255u;
    float4 a = shape_rgba(w0.x);
    float4 b = shape_rgba(w0.y);
    float bevel = asfloat(w0.w);
    if (kind == PAINT_NONE)
        return float4(0.0);
    float4 c = a;
    if (kind == PAINT_GRADIENT) {
        float t = 0.0;
        if (axis == AXIS_VERTICAL)
            t = p.uv.y / max(p.size.y, 1e-4);
        else if (axis == AXIS_HORIZONTAL)
            t = p.uv.x / max(p.size.x, 1e-4);
        else if (axis == AXIS_DEPTH)
            t = p.t_depth;
        else
            t = length((p.uv - 0.5 * p.size) / max(0.5 * p.size, 1e-4)) * 0.70710678;
        t = saturate(t);
        uint4 w1 = overlay_shapes[at + 1];
        float split = asfloat(w1.z);
        if (split <= 0.0)
            c = lerp(a, b, t);
        else if (t < split)
            c = lerp(a, b, t / split);
        else
            c = lerp(shape_rgba(w1.x), shape_rgba(w1.y), (t - split) / max(1.0 - split, 1e-4));
    }
    float shade = bevel * dot(p.normal, LIGHT);
    if (shade != 0.0)
        c.rgb = saturate(c.rgb * (1.0 + shade) + max(shade, 0.0) * 0.12);
    return c;
}

// Which layer `depth` (whole pixels inwards) falls in, and where its band starts and ends:
// layer == count past the stack.
void shape_layer_of(float depth, float widths_px[6], uint count, out uint layer, out float lo, out float hi)
{
    layer = count;
    lo = 0.0;
    hi = 0.0;
    float start = 0.0;
    for (uint i = 0; i < count; i++) {
        float end = start + widths_px[i];
        if (depth < end) {
            layer = i;
            lo = start;
            hi = end;
            return;
        }
        start = end;
    }
    lo = start;
}

// The colour of record `index` (its first word) at `uv` units from its top-left.
float4 shape_color(uint index, float2 uv)
{
    float4 head = asfloat(overlay_shapes[index + SHAPE_HEAD]);
    uint4 bits_word = overlay_shapes[index + SHAPE_BITS];
    float4 widths_a = asfloat(overlay_shapes[index + SHAPE_WIDTHS]);
    float4 widths_b = asfloat(overlay_shapes[index + SHAPE_WIDTHS + 1]);
    float widths[6] = { widths_a.x, widths_a.y, widths_a.z, widths_a.w, widths_b.x, widths_b.y };
    float2 size = head.xy;
    float ppu = max(head.z, 1e-4);
    float radius = head.w * ppu;
    uint bits = bits_word.x;
    uint count = min(bits & 15u, MAX_LAYERS);
    bool has_gauge = (bits & 16u) != 0u;
    bool vertical = (bits & 32u) != 0u;
    uint core = (bits >> 7) & 7u;
    uint hide = (bits >> 16) & 255u;
    uint lines_word = overlay_shapes[index + SHAPE_GAUGE].w;
    uint ncol = lines_word & 255u;
    uint nrow = (lines_word >> 8) & 255u;
    float corner = asfloat(bits_word.y);
    float emboss = asfloat(bits_word.z);
    float divider = asfloat(bits_word.w);

    // layer widths in whole pixels, at least one each; where the core layer starts and ends
    float wpx[6] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    float border = 0.0;
    float core_lo = 0.0, core_hi = 0.0;
    for (uint i = 0; i < count; i++) {
        wpx[i] = max(round(widths[i] * ppu), 1.0);
        if (i == core) {
            core_lo = border;
            core_hi = border + wpx[i];
        }
        border += wpx[i];
    }

    float2 px = uv * ppu;
    float2 extent = size * ppu;
    // past the rect (the shape's bleed): how far out, in whole pixels; only dividers draw there
    float2 past = max(-px, px - extent);
    float outside = max(past.x, past.y);
    // the rect: distance to each side, the nearest one's outward normal
    float dl = px.x, dr = extent.x - px.x, dt = px.y, db = extent.y - px.y;
    float depth = min(min(dl, dr), min(dt, db));
    float2 normal = float2(0.0, -1.0);
    if (depth == dl) normal = float2(-1.0, 0.0);
    else if (depth == dr) normal = float2(1.0, 0.0);
    else if (depth == db) normal = float2(0.0, 1.0);
    float alpha = 1.0;
    if (radius > 0.0 && outside <= 0.0) {
        float2 c = clamp(px, float2(radius), extent - radius);
        float2 d = px - c;
        if (d.x != 0.0 && d.y != 0.0) {
            depth = radius - length(d);
            normal = normalize(d);
        }
        alpha = saturate(depth + 0.5);
        if (alpha <= 0.0)
            return float4(0.0);
    }
    float edge_depth = depth;

    // the segment the nearest side's pixel belongs to; hidden ones show the fill
    float arm = max(corner * ppu, border);
    uint segment;
    if (normal.y < -0.5)
        segment = px.x < arm ? SEG_TOP_LEFT : px.x > extent.x - arm ? SEG_TOP_RIGHT : SEG_TOP;
    else if (normal.y > 0.5)
        segment = px.x < arm ? SEG_BOTTOM_LEFT : px.x > extent.x - arm ? SEG_BOTTOM_RIGHT : SEG_BOTTOM;
    else if (normal.x < -0.5)
        segment = px.y < arm ? SEG_TOP_LEFT : px.y > extent.y - arm ? SEG_BOTTOM_LEFT : SEG_LEFT;
    else
        segment = px.y < arm ? SEG_TOP_RIGHT : px.y > extent.y - arm ? SEG_BOTTOM_RIGHT : SEG_RIGHT;
    float frame_depth = (hide & segment) != 0u ? 1e9 : floor(depth);

    // grid dividers: the deepest of the dividers the pixel is in, measured from their sides
    // a divider is the layers out to the core, mirrored, the core filling its middle
    float width_px = divider > 0.0 ? max(round(divider * ppu), 1.0) : (count > 0u ? 2.0 * core_lo + (core_hi - core_lo) : 0.0);
    float divider_depth = -1.0;
    float2 divider_normal = float2(0.0);
    uint lines = index + SHAPE_WORDS;
    for (uint l = 0; l < ncol + nrow; l++) {
        float centre = asfloat(overlay_shapes[lines + l / 4u][l % 4u]) * ppu;
        float along = l < ncol ? px.x : px.y;
        float left = round(centre - 0.5 * width_px);
        float d = min(along - left, left + width_px - along);
        if (d < 0.0)
            continue;
        d = floor(d);
        if (d > divider_depth) {
            divider_depth = d;
            float side = along < left + 0.5 * width_px ? -1.0 : 1.0;
            // the cell beside it is the divider's outside
            divider_normal = l < ncol ? float2(-side, 0.0) : float2(0.0, -side);
        }
    }

    ShapePoint p;
    p.uv = uv;
    p.size = size;
    p.t_depth = 0.0;
    p.normal = float2(0.0);

    // the frame wins out to the end of its core; past that (its inner layers, the fill) a divider
    // cuts through, so a divider's core runs into the frame's and joins it
    bool in_divider = divider_depth >= 0.0 && frame_depth >= core_hi;
    if (outside > 0.0) {
        // a bleed: the neighbour's frame or divider of the same profile lies beyond the edge, as deep as the pixel is
        // far out; where this shape's divider runs on, the deeper of the two shows, as where dividers cross
        if (divider_depth < 0.0)
            return float4(0.0);
        in_divider = true;
        divider_depth = max(divider_depth, floor(outside));
    }
    float d = in_divider ? divider_depth : frame_depth;
    float2 n = in_divider ? divider_normal : normal;

    uint layer;
    float lo, hi;
    shape_layer_of(d, wpx, count, layer, lo, hi);
    if (in_divider && count > 0u && d >= core_lo) {
        // the core fills a divider's middle
        layer = core;
        lo = core_lo;
        hi = max(0.5 * width_px, core_lo + 1.0);
    }

    float4 color;
    if (layer < count) {
        p.t_depth = saturate((d + 0.5 - lo) / max(hi - lo, 1.0));
        p.normal = n;
        color = shape_paint(index + SHAPE_LAYERS + PAINT_WORDS * layer, p);
    } else {
        float2 inner = max(extent - 2.0 * border, float2(1.0));
        // the fill's depth is a pill's: the distance from the inner rect's spine (its long middle line, a point when
        // square) over its half thickness, so the levels are rounded with no crease where two edges meet
        float half_thick = max(0.5 * min(inner.x, inner.y), 1.0);
        float2 centre = 0.5 * extent;
        float2 reach = max(0.5 * inner - half_thick, float2(0.0));
        float2 off = abs(px - centre) - reach;
        p.t_depth = saturate(1.0 - length(max(off, float2(0.0))) / half_thick);
        color = shape_paint(index + SHAPE_FILL, p);
        if (has_gauge) {
            float4 g = asfloat(overlay_shapes[index + SHAPE_GAUGE]);
            float t = vertical ? (extent.y - border - px.y) / inner.y : (px.x - border) / inner.x;
            if (t < g.x)
                color = shape_paint(index + SHAPE_GAUGE_PAINT, p);
            else if (t < g.y)
                color = shape_paint(index + SHAPE_GHOST_PAINT, p);
        }
        // the inner shadow: the inner rect moved by its offset; it darkens the fill from each edge, fading smoothly out
        // over the blur. The two axes' fades multiply, so the corners round off with no crease
        uint4 sw = overlay_shapes[index + SHAPE_SHADOW];
        float4 shadow = shape_rgba(sw.x);
        if (shadow.a > 0.0) {
            float3 s = asfloat(sw.yzw);
            float2 q = px - s.yz * ppu;
            float2 lo2 = float2(border), hi2 = extent - border;
            float2 in2 = min(q - lo2, hi2 - q);
            float2 lit = smoothstep(0.0, 1.0, saturate(in2 / max(s.x * ppu, 1.0)));
            color.rgb = lerp(color.rgb, shadow.rgb, shadow.a * (1.0 - lit.x * lit.y));
        }
    }

    // a raised or sunk band along the outer edge, over all
    if (emboss != 0.0 && edge_depth < abs(emboss) * ppu) {
        float s = sign(emboss) * 0.35 * dot(normal, LIGHT);
        color.rgb = saturate(color.rgb * (1.0 + s) + max(s, 0.0) * 0.1);
    }
    color.a *= alpha;
    return color;
}
