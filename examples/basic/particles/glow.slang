#include "material.slang"

[shader("fragment")]
float4 fs_main(VertexOut v) : SV_Target0
{
    Material m = node_material(v);
    return float4(v.color.rgb * m.params[0].x, v.color.a);
}
