// The plain ribbon look: its colour, brightest along the middle, softening to the edges; noise
// breaks it into streaks.
#include "ribbon.slang"

[shader("fragment")]
float4 fs_main(RibbonOut v) : SV_Target0
{
    float time = views[gpu.camera_index].time;
    float edge = 1.0 - v.across * v.across;
    float n = fbm(float3(v.along * 6.0 - time * v.look.y, v.across * 1.5, v.look.w), 3, 11u);
    float streak = lerp(1.0, saturate(0.6 + n * 1.2), v.look.z);
    float a = v.color.a * v.opacity * edge * streak;
    return float4(v.color.rgb * a * v.look.x, a);
}
