#include "particle_common.slang"

static const float3 AXIS = float3(0.0, 0.0, -3.0);

void update(inout Particle p, inout float4 tint, Emitter e, float dt)
{
    float3 inward = float3(AXIS.x, p.position.y, AXIS.z) - p.position;
    p.velocity += (inward * 3.0 + cross(float3(0.0, 1.0, 0.0), inward) * 4.0) * dt;
    p.values.x += dt;
    tint.rgb *= 0.6 + 0.4 * sin(p.values.x * 12.0);
}

#include "particle_update.slang"
