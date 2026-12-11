// What the particle shaders share: the particle and emitter layouts (particles.odin) and the
// random numbers particles are spawned with.
#pragma once

// a particle is dead when life <= 0
struct Particle {
    float3 position;
    float size_start;
    float3 velocity;
    float size_end;
    float4 color_start;
    float4 color_end;
    float life;
    float max_life;
    float weight;
    uint texture_index;
    float drag;
    // its emitter's blend: the alive list it is drawn from
    uint list;
    // yours: an update shader keeps what it likes here
    float2 values;
    // its emitter's orientation (a quaternion x, y, z, w) when it was born
    float4 turn;
}

struct Emitter {
    float3 initial_velocity;
    float velocity_spread;
    float4 color_start;
    float4 color_end;
    float position_spread;
    float size_start;
    float size_end;
    float particle_lifetime;
    float weight;
    float weight_spread;
    // read by render, which counts each frame's new particles
    float emission_rate;
    uint texture;
    float drag;
    // 0 alpha-blended, 1 added
    uint blend;
    float spin;
    float frame_rate;
    uint mesh;
    uint material;
    uint first_slot;
    uint capacity;
    uint frame_count;
    uint update;
    uint no_shadow;
    uint _pad;
}

struct ForceField {
    float tangent_strength;
    float strength;
    float area_of_effect;
}

struct ForceFieldPlacement {
    uint force_field;
    uint node;
}

// PCG hash: independent, well-distributed 32-bit outputs even when inputs differ by 1, so
// spawn positions do not cluster when the emitter index dominates the seed.
uint pcg_hash(uint state_in)
{
    uint state = state_in * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28) + 4)) ^ state) * 277803737u;
    return (word >> 22) ^ word;
}

float rand_unit(uint seed)
{
    return float(pcg_hash(seed)) * (1.0 / 4294967296.0);
}

// A random vector within a sphere of `radius`; each component from an independent hash.
float3 random_in_sphere(float radius, uint seed)
{
    float a = rand_unit(seed);
    float b = rand_unit(seed + 1);
    float c = rand_unit(seed + 2);
    float theta = a * 6.28318530718;
    float cos_phi = 2.0 * b - 1.0;
    float sin_phi = sqrt(max(0.0, 1.0 - cos_phi * cos_phi));
    float r = pow(c, 1.0 / 3.0) * radius;
    return float3(r * sin_phi * cos(theta), r * sin_phi * sin(theta), r * cos_phi);
}
