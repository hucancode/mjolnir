// The smoke ribbon look: soft billowing wisps covering what is behind them, widening and
// thinning out toward the tail.
#include "ribbon.slang"

[shader("fragment")]
float4 fs_main(RibbonOut v) : SV_Target0
{
    float time = views[gpu.camera_index].time;
    float n = fbm(float3(v.along * 4.0 - time * (v.look.y + 0.5), v.across * 1.2, v.look.w + time * 0.3), 4, 17u);
    float body = saturate(1.0 - v.across * v.across) * saturate(0.55 + n * (0.6 + v.look.z));
    float density = body * smoothstep(0.0, 0.2, v.along) * (1.0 - v.along) * v.opacity * v.color.a;
    return float4(v.color.rgb * v.look.x, density * 0.6);
}
