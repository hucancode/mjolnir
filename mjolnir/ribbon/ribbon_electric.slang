// The electric ribbon look: a bright core jumping about inside a faint glow, in steps.
#include "ribbon.slang"

[shader("fragment")]
float4 fs_main(RibbonOut v) : SV_Target0
{
    float time = views[gpu.camera_index].time;
    float step_time = floor(time * 30.0);
    float jump = value_noise(float3(v.along * 10.0, step_time * 0.37, v.look.w), 5u) * 0.6;
    jump += value_noise(float3(v.along * 31.0, step_time * 0.53, v.look.w), 6u) * 0.25 * (1.0 + v.look.z);
    float d = v.across - jump;
    float core = exp(-d * d * 40.0);
    float glow = exp(-v.across * v.across * 2.0);
    float light = (core + 0.25 * glow) * (1.0 - v.along) * v.opacity * v.color.a * v.look.x;
    return float4((v.color.rgb * glow + float3(1.0, 1.0, 1.0) * core) * light * 2.0, 0.0);
}
