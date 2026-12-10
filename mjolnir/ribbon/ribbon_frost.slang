// The frost ribbon look: a crisp pale band, crystalline grain and glints, frayed by noise.
#include "ribbon.slang"

[shader("fragment")]
float4 fs_main(RibbonOut v) : SV_Target0
{
    float time = views[gpu.camera_index].time;
    float n = fbm(float3(v.along * 9.0 - time * v.look.y, v.across * 2.0, v.look.w), 3, 9u);
    float band = smoothstep(1.0, 0.65 + 0.25 * n * v.look.z, abs(v.across));
    float cell = random01(asuint(floor(v.along * 40.0) + floor(v.across * 3.0) * 13.0 + floor(time * 8.0) * 5.0), 21u);
    float glint = step(0.96, cell);
    float light = band * (1.0 - v.along) * v.opacity * v.color.a * v.look.x;
    return float4((v.color.rgb * (0.8 + 0.3 * n) + float3(1.0, 1.0, 1.0) * glint) * light * 1.5, 0.0);
}
