// The 2D overlay: pixel-space vertices through an orthographic projection, one texture and sampler per
// batch (a push on Vulkan, the pass's single texture group on wgpu). Glyph atlases are white
// with coverage in alpha, so one multiply serves glyphs, solid quads (white texture) and images.
// Vertex colours are sRGB, as authored; they are made linear here, as the sRGB target expects.
// A vertex naming a shape draws it procedurally instead (ui_shape.slang).
#include "common.slang"

struct OverlayPush {
    float4x4 projection;
    uint texture_id; // the bindless index on Vulkan; wgpu binds the texture instead
    uint sampler_id;
}
PUSH_BLOCK(OverlayPush, overlay)

#if BACKEND_WGPU
[vk::binding(0, 1)] Texture2D batch_texture;
#else
[vk::binding(0, TEXTURES_SET)] Texture2D textures[];
#endif

#include "ui_shape.slang"

// A vertex shape with this bit names a glyph stroke record (ui.GLYPH_STROKE): one word, the
// glyph's rect in atlas texels (x0 | y0 << 16, x1 | y1 << 16) and the stroke radius in texels.
static const uint GLYPH_STROKE = 0x80000000u;
static const int MAX_STROKE = 8; // ui.MAX_STROKE

// The batch texture's texel `q`, fetched whole (no sampler, so any control flow may do it).
float4 batch_texel(int2 q)
{
#if BACKEND_WGPU
    return batch_texture.Load(int3(q, 0));
#else
    return textures[NonUniformResourceIndex(overlay.texture_id)].Load(int3(q, 0));
#endif
}

// A glyph's stroke at `uv` (atlas texels): its coverage dilated by a disk of the record's radius,
// read only inside the glyph's own rect so neighbours in the atlas never bleed in.
float glyph_stroke(uint record, float2 uv)
{
    uint4 w = overlay_shapes[record];
    int2 lo = int2(int(w.x & 0xffffu), int(w.x >> 16));
    int2 hi = int2(int(w.y & 0xffffu), int(w.y >> 16));
    float r = asfloat(w.z);
    int ri = min(int(ceil(r)), MAX_STROKE);
    int2 c = int2(floor(uv));
    float a = 0.0;
    for (int dy = -ri; dy <= ri; dy++) {
        for (int dx = -ri; dx <= ri; dx++) {
            int2 q = c + int2(dx, dy);
            if (q.x < lo.x || q.y < lo.y || q.x >= hi.x || q.y >= hi.y)
                continue;
            float d = length(float2(q) + 0.5 - uv);
            a = max(a, batch_texel(q).a * saturate(r + 0.5 - d));
        }
    }
    return a;
}

struct VertexOut {
    float4 clip : SV_Position;
    [vk::location(0)] float4 color : COLOR0;
    [vk::location(1)] float2 uv : TEXCOORD0;
    // a shape record + 1 (ui_shape.slang), 0 for a textured quad
    [vk::location(2)] nointerpolation uint shape : SHAPE;
}

[shader("vertex")]
VertexOut vs_main([vk::location(0)] float2 position : POSITION, [vk::location(1)] float2 uv : TEXCOORD0, [vk::location(2)] float4 color : COLOR0, [vk::location(3)] uint shape : SHAPE)
{
    VertexOut o;
    o.clip = clip_output(mul(overlay.projection, float4(position, 0.0, 1.0)));
    o.color = float4(srgb_to_linear(color.rgb), color.a);
    o.uv = uv;
    o.shape = shape;
    return o;
}

[shader("fragment")]
float4 fs_main(VertexOut v) : SV_Target0
{
    // sampled before the shape branch: WGSL only allows implicit-derivative sampling in uniform control flow,
    // and the shape id is a per-vertex value
#if BACKEND_WGPU
    // a sampler cannot be picked into a variable here: branch on the batch's (uniform) choice
    float4 t;
    if (overlay.sampler_id == SAMPLER_LINEAR_CLAMP)
        t = batch_texture.Sample(linear_clamp, v.uv);
    else
        t = batch_texture.Sample(nearest_clamp, v.uv);
#else
    float4 t = textures[NonUniformResourceIndex(overlay.texture_id)].Sample(sampler_of(overlay.sampler_id), v.uv);
#endif
    if ((v.shape & GLYPH_STROKE) != 0u)
        return v.color * float4(1.0, 1.0, 1.0, glyph_stroke((v.shape & ~GLYPH_STROKE) - 1u, v.uv));
    if (v.shape != 0u) {
        float4 c = shape_color(v.shape - 1u, v.uv);
        return v.color * float4(srgb_to_linear(c.rgb), c.a);
    }
    return v.color * t;
}
