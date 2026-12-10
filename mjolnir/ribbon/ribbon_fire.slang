// The fire ribbon look: a hot white core fading to its colour, torn into licking flames that
// run back from the head and thin out toward the tail.
#include "ribbon.slang"

[shader("fragment")]
float4 fs_main(RibbonOut v) : SV_Target0
{
    float time = views[gpu.camera_index].time;
    float n = fbm(float3(v.along * 7.0 - time * (v.look.y + 1.5), v.across * 1.8, v.look.w + time * 0.7), 4, 3u);
    // flames: the band narrows with the noise and the distance from the head
    float width = (1.0 - v.along * 0.6) * (0.75 + 0.45 * n);
    float shape = saturate(1.0 - abs(v.across) / max(width, 1e-3));
    float erode = smoothstep(0.0, 0.35, shape - v.along * v.look.z * 0.6 + n * v.look.z * 0.3);
    float core = shape * shape * (1.0 - v.along);
    float3 rgb = lerp(v.color.rgb, float3(1.0, 0.95, 0.8), saturate(core * 1.5));
    float rounded = smoothstep(0.0, 0.12, v.along);
    float light = erode * (1.0 - v.along * 0.8) * rounded * v.opacity * v.color.a * v.look.x;
    return float4(rgb * light, 0.0);
}
