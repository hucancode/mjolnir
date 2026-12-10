// The interface of a ribbon draw shader (ribbon.shader_create): include this, then write fs_main
// taking a RibbonOut. The vertex stage here turns each ribbon into a strip facing the camera: per
// segment one quad, its width easing from width_start at the head to width_end at the tail. A
// fragment gets
//   along   0 at the head .. 1 at the tail
//   across  -1 .. 1 from one edge to the other
//   speed   how fast the ribbon moves there, units/s (stretch, streaks)
//   opacity 1 while pinned, down to 0 as a released ribbon fades out
//   color   color_start .. color_end along it
//   look    its glow, scroll, noise and a seed of its own (Ribbon's fields of those names)
// and views[gpu.camera_index] (gpu.slang): .time and the rest.
//
//     #include "ribbon.slang"
//     [shader("fragment")]
//     float4 fs_main(RibbonOut v) : SV_Target0 { return v.color * v.opacity * (1.0 - abs(v.across)); }
struct Params {
    uint first;
}
#include "gpu.slang"
#include "noise.slang"

static const uint RIBBON_POINTS = 16;
static const float2 RIBBON_CORNERS[6] = { float2(0.0, -1.0), float2(1.0, -1.0), float2(1.0, 1.0), float2(0.0, -1.0), float2(1.0, 1.0), float2(0.0, 1.0) };

struct Strand {
    // xyz, w: speed
    float4 points[RIBBON_POINTS];
    float4 color_start;
    float4 color_end;
    // width at the head, width at the tail, opacity, point count
    float4 shape;
    // glow, scroll, noise, seed
    float4 look;
}

[vk::binding(0, 1)] StructuredBuffer<Strand> strands;

struct RibbonOut {
    float4 clip : SV_Position;
    [vk::location(0)] float along : TEXCOORD0;
    [vk::location(1)] float across : TEXCOORD1;
    [vk::location(2)] float speed : TEXCOORD2;
    [vk::location(3)] nointerpolation float opacity : TEXCOORD3;
    [vk::location(4)] float4 color : COLOR0;
    [vk::location(5)] nointerpolation float4 look : TEXCOORD4;
}

[shader("vertex")]
RibbonOut vs_main(uint vertex : SV_VulkanVertexID, uint instance : SV_VulkanInstanceID)
{
    View view = views[gpu.camera_index];
    Strand s = strands[gpu.params.first + instance];
    uint count = uint(s.shape.w);
    uint segment = vertex / 6;
    float2 corner = RIBBON_CORNERS[vertex % 6];
    uint i = min(segment + uint(corner.x), count - 1);
    float3 p = s.points[i].xyz;
    float3 tangent = s.points[min(i + 1, count - 1)].xyz - s.points[max(int(i) - 1, 0)].xyz;
    float3 to_eye = view.position.xyz - p;
    float3 side = cross(tangent, to_eye);
    float side_len = length(side);
    float3 eye_right = float3(view.view[0].x, view.view[0].y, view.view[0].z);
    side = side_len > 1e-6 ? side / side_len : eye_right;
    float along = float(i) / float(count - 1);
    float width = lerp(s.shape.x, s.shape.y, along);

    RibbonOut o;
    o.clip = segment + 1 < count ? clip_output(mul(view.view_projection, float4(p + side * (corner.y * width * 0.5), 1.0))) : CLIP_DISCARD;
    o.along = along;
    o.across = corner.y;
    o.speed = s.points[i].w;
    o.opacity = s.shape.z;
    o.color = lerp(s.color_start, s.color_end, along);
    o.look = s.look;
    return o;
}
