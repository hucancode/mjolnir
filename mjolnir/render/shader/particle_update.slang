// The interface of an update shader of mesh particles (render.particle_shader_create): each frame
// it runs once per particle of a mesh emitter, after the built-in motion, and the particle's node
// is written from what it leaves. Define update between including particle_common.slang and
// this:
//
//     #include "particle_common.slang"
//     void update(inout Particle p, inout float4 tint, Emitter e, float dt)
//     {
//         p.velocity += normalize(-p.position) * dt * 4.0;
//         tint.rgb *= 0.5 + 0.5 * sin(p.life * 10.0);
//     }
//     #include "particle_update.slang"
//
// p is the particle (particle_common.slang; p.values is yours, kept from frame to frame), tint
// its node's tint, starting from its emitter's colors at its age (a material shader reads it as
// node_tint, or multiplied into v.color), e its emitter; a life set to 0 kills it.
#pragma once
#include "common.slang"
#include "particle_common.slang"

SCENE_BUFFER_RW(Node, nodes, 1, 0)
SCENE_BUFFER(Emitter, emitters, 6, 1)
SCENE_BUFFER_RW(Particle, particles, 8, 2)
SCENE_BUFFER(ForceField, force_fields, 7, 3)
SCENE_BUFFER(ForceFieldPlacement, placements, 20, 4)

struct ParticleUpdatePush {
    uint emitter;
    // the emitter's first particle and how many it has
    uint base;
    uint count;
    float delta_time;
    uint force_fields;
}
PUSH_BLOCK(ParticleUpdatePush, update_push)

#include "particle_motion.slang"

// The rotation by `angle` radians about unit `axis` (Rodrigues).
float3x3 rotation_about(float3 axis, float angle)
{
    float c = cos(angle);
    float s = sin(angle);
    float3 a = axis * (1.0 - c);
    return float3x3(
        a.x * axis.x + c, a.x * axis.y - s * axis.z, a.x * axis.z + s * axis.y,
        a.y * axis.x + s * axis.z, a.y * axis.y + c, a.y * axis.z - s * axis.x,
        a.z * axis.x - s * axis.y, a.z * axis.y + s * axis.x, a.z * axis.z + c);
}

[shader("compute")]
[numthreads(64, 1, 1)]
void main(uint3 gid : SV_DispatchThreadID)
{
    uint k = gid.x;
    if (k >= update_push.count) { return; }
    uint i = update_push.base + k;
    float dt = update_push.delta_time;
    Emitter e = emitters[update_push.emitter];
    bool was_live = particles[i].life > 0.0;
    if (was_live) {
        simulate(i, dt, update_push.force_fields);
    }
    Particle p = particles[i];
    float ratio = clamp(p.life / max(p.max_life, 1e-6), 0.0, 1.0);
    float4 tint = lerp(p.color_end, p.color_start, ratio);
    if (was_live) {
        update(p, tint, e, dt);
        particles[i] = p;
    }
    float live = float(p.life > 0.0);
    float age = p.max_life - p.life;
    float3 axis = normalize(random_in_sphere(1.0, i * 3u) + float3(0.0, 1e-3, 0.0));
    float3x3 turn = mul(rotation_of(p.turn), rotation_about(axis, e.spin * age)) * (lerp(p.size_end, p.size_start, ratio) * live);
    uint slot = e.first_slot + k;
    Node node = nodes[slot];
    node.world_matrix = float4x4(
        float4(turn[0], p.position.x),
        float4(turn[1], p.position.y),
        float4(turn[2], p.position.z),
        float4(0.0, 0.0, 0.0, 1.0));
    node.frame = uint(max(age * e.frame_rate, 0.0)) % max(e.frame_count, 1u);
    node.tint = tint;
    node.flags = (node.flags & ~NODE_FLAG_VISIBLE) | (p.life > 0.0 ? NODE_FLAG_VISIBLE : 0u);
    nodes[slot] = node;
}
