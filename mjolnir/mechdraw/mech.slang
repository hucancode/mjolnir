// Mech nodes (mech.Drawer): every node of one unit mesh, one instance each, its placement and
// colour from the nodes buffer, Blinn-Phong lit by one light; a glowing node adds its colour as bright as it glows.
struct Params {
    uint first;
    uint _pad0;
    uint _pad1;
    uint _pad2;
    // xyz: toward the light
    float4 light;
    // ambient share, specular brightness, shininess
    float4 shade;
}
#include "gpu.slang"

struct MechNode {
    // rows of its placement
    float4 rows[3];
    // rgb, a: glow
    float4 color;
}

[vk::binding(0, 1)] StructuredBuffer<MechNode> nodes;

struct MechNodeOut {
    float4 clip : SV_Position;
    [vk::location(0)] float3 world : TEXCOORD0;
    [vk::location(1)] float3 normal : NORMAL;
    [vk::location(2)] nointerpolation float4 color : COLOR0;
}

float3 placed(MechNode p, float3 position)
{
    float4 at = float4(position, 1.0);
    return float3(dot(p.rows[0], at), dot(p.rows[1], at), dot(p.rows[2], at));
}

// A normal carried by a placement of rotation and scale: along each column, shrunk by the square of its length.
float3 placed_normal(MechNode p, float3 n)
{
    float3 sum = float3(0.0, 0.0, 0.0);
    for (int i = 0; i < 3; i++) {
        float3 column = float3(p.rows[0][i], p.rows[1][i], p.rows[2][i]);
        sum += column * (n[i] / dot(column, column));
    }
    return normalize(sum);
}

[shader("vertex")]
MechNodeOut vs_main(MeshVertex v, uint instance : SV_InstanceID)
{
    MechNode p = nodes[gpu.params.first + instance];
    MechNodeOut o;
    o.world = placed(p, v.position);
    o.normal = placed_normal(p, v.normal);
    o.clip = clip_output(mul(views[gpu.camera_index].view_projection, float4(o.world, 1.0)));
    o.color = p.color;
    return o;
}

[shader("fragment")]
float4 fs_main(MechNodeOut v) : SV_Target0
{
    float3 n = normalize(v.normal);
    float3 to_light = normalize(gpu.params.light.xyz);
    float3 to_eye = normalize(views[gpu.camera_index].position.xyz - v.world);
    float diffuse = max(dot(n, to_light), 0.0);
    float highlight = diffuse > 0.0 ? pow(max(dot(n, normalize(to_light + to_eye)), 0.0), gpu.params.shade.z) : 0.0;
    float3 rgb = v.color.rgb * (gpu.params.shade.x + diffuse + v.color.a) + highlight * gpu.params.shade.y;
    return float4(rgb, 1.0);
}

struct ShadowOut {
    float4 clip : SV_Position;
#if !BACKEND_WGPU
    uint layer : SV_RenderTargetArrayIndex;
#endif
}

[shader("vertex")]
ShadowOut vs_shadow(MeshVertex v, uint instance : SV_InstanceID)
{
    ShadowDraw d = shadow_draw(instance);
    MechNode p = nodes[gpu.params.first + d.instance];
    ShadowOut o;
    o.clip = clip_output(mul(d.view.view_projection, float4(placed(p, v.position), 1.0)));
#if !BACKEND_WGPU
    o.layer = d.view.layer;
#endif
    return o;
}
