// HighlightEffect: an outline and a glow around the pixels the highlight mask (the second image)
// marks, in the color of the nearest marked pixel.
struct Effect {
    float outline;
    float glow;
}
#include "post.slang"

// render.MAX_HIGHLIGHT_PIXELS
static const float MAX_HIGHLIGHT_PIXELS = 16.0;
static const uint DIRECTIONS = 12;

[shader("fragment")]
float4 fs_main(PostIn v) : SV_Target0
{
    Effect e = effect();
    float4 scene = post_input(v.uv);
    if (post_second_level(v.uv).a > 0.5) {
        return scene;
    }
    float reach = min(e.outline + e.glow, MAX_HIGHLIGHT_PIXELS);
    float2 texel = 1.0 / post_resolution();
    float distance = reach + 1.0;
    float3 color = float3(0.0);
    for (float r = 1.0; r <= reach && distance > reach; r += 1.0) {
        for (uint i = 0; i < DIRECTIONS; i++) {
            float angle = 6.2831853 * float(i) / float(DIRECTIONS);
            float4 mask = post_second_level(v.uv + float2(cos(angle), sin(angle)) * r * texel);
            if (mask.a > 0.5) {
                distance = r;
                color = mask.rgb;
            }
        }
    }
    float fade = saturate(1.0 - (distance - e.outline) / max(e.glow, 1e-3));
    float cover = distance <= e.outline ? 1.0 : fade * fade;
    cover *= float(distance <= reach);
    return float4(lerp(scene.rgb, color, cover), scene.a);
}
