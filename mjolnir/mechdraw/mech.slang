// Mech nodes (mech.Drawer): every node of one unit mesh, one instance each, its placement and
// colour from the nodes buffer. Faces are lit flat in three tones by the way they face the light:
// shade, base and light of the node's colour; a glowing node adds its colour lit.
struct Params {
    uint first;
    uint _pad0;
    uint _pad1;
    uint _pad2;
    // xyz: toward the light
    float4 light;
    // shade, base and light tones, then how bright a glow lights
    float4 tones;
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
    [vk::location(1)] nointerpolation float4 color : COLOR0;
}

float3 placed(MechNode p, float3 position)
{
    float4 at = float4(position, 1.0);
    return float3(dot(p.rows[0], at), dot(p.rows[1], at), dot(p.rows[2], at));
}

[shader("vertex")]
MechNodeOut vs_main(MeshVertex v, uint instance : SV_InstanceID)
{
    MechNode p = nodes[gpu.params.first + instance];
    MechNodeOut o;
    o.world = placed(p, v.position);
    o.clip = clip_output(mul(views[gpu.camera_index].view_projection, float4(o.world, 1.0)));
    o.color = p.color;
    return o;
}

[shader("fragment")]
float4 fs_main(MechNodeOut v) : SV_Target0
{
    float3 n = normalize(cross(ddx(v.world), ddy(v.world)));
    float3 to_eye = views[gpu.camera_index].position.xyz - v.world;
    n = dot(n, to_eye) < 0.0 ? -n : n;
    float lit = 0.5 + 0.5 * dot(n, normalize(gpu.params.light.xyz));
    float tone = lit < 1.0 / 3.0 ? gpu.params.tones.x : (lit < 2.0 / 3.0 ? gpu.params.tones.y : gpu.params.tones.z);
    return float4(v.color.rgb * (tone + v.color.a * gpu.params.tones.w), 1.0);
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
