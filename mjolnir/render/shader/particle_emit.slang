// Spawns the frame's new particles: one thread per new particle, written after its placement's
// previous one in the placement's destination, the ring or a mesh emitter's range; once full,
// new particles overwrite the oldest.
#include "common.slang"
#include "particle_common.slang"

// Where an emitter is attached; placement i emits the frame's new particles
// [emit_first, the next placement's emit_first), new particle k of it to
// particles[dest_base + (dest_cursor + k) % dest_capacity].
struct EmitterPlacement {
    uint emitter;
    uint node;
    uint emit_first;
    uint burst;
    uint dest_base;
    uint dest_capacity;
    uint dest_cursor;
    uint _pad;
}

SCENE_BUFFER(Node, nodes, 1, 0)
SCENE_BUFFER(Emitter, emitters, 6, 1)
SCENE_BUFFER_RW(Particle, particles, 8, 2)
SCENE_BUFFER(EmitterPlacement, placements, 19, 3)

struct ParticleSystemParams {
    uint emitter_placement_count;
    uint force_field_placement_count;
    float delta_time;
    uint frame_counter;
    // new particles this frame
    uint emit_total;
    // ring slot of the first one
    uint emit_cursor;
    // the ring's slots (Config.particles)
    uint capacity;
}
PUSH_BLOCK(ParticleSystemParams, params)

// The placement whose range [emit_first, next placement's emit_first) holds new particle
// `id`: the last placement with emit_first <= id. Placements with no new particles share
// their successor's emit_first and are never picked.
uint find_placement(uint id)
{
    uint lo = 0;
    uint hi = params.emitter_placement_count;
    while (lo < hi) {
        uint mid = (lo + hi) / 2;
        if (placements[mid].emit_first <= id) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo - 1;
}

[shader("compute")]
[numthreads(64, 1, 1)]
void main(uint3 gid : SV_DispatchThreadID)
{
    uint id = gid.x;
    if (id >= params.emit_total) { return; }
    uint placement_index = find_placement(id);
    EmitterPlacement placed = placements[placement_index];
    Emitter emitter = emitters[placed.emitter];
    uint idx = placed.dest_base + (placed.dest_cursor + id - placed.emit_first) % placed.dest_capacity;
    // varies across frames, placements and particles: without frame_counter low-rate emitters
    // would spawn at the same point every frame
    uint seed = pcg_hash(idx
        ^ (params.frame_counter * 2654435761u)
        ^ (placement_index * 374761393u)
        ^ ((id - placed.emit_first) * 2246822519u));
    float4x4 world = nodes[placed.node].world_matrix;
    float3x3 rotation = mat3_of(world);
    float3 translation = float3(world[0][3], world[1][3], world[2][3]);
    // emitter position + random spread (local spread rotated into world space)
    float3 position = translation + mul(rotation, random_in_sphere(emitter.position_spread, seed));
    // initial_velocity + random spread, in local space
    // by component: naga's Metal output cannot add a packed struct vec3 to a vector
    float3 initial = float3(emitter.initial_velocity.x, emitter.initial_velocity.y, emitter.initial_velocity.z);
    float3 velocity = mul(rotation, initial + random_in_sphere(emitter.velocity_spread, seed + 7));
    float lifetime = emitter.particle_lifetime;
    float weight = emitter.weight + (rand_unit(seed + 13) - 0.5) * emitter.weight_spread;
    Particle p;
    p.position = position;
    p.size_start = emitter.size_start;
    p.velocity = velocity;
    p.size_end = emitter.size_end;
    p.color_start = emitter.color_start;
    p.color_end = emitter.color_end;
    p.life = lifetime;
    p.max_life = lifetime;
    p.weight = weight;
    p.texture_index = emitter.texture;
    p.drag = emitter.drag;
    p.list = emitter.blend;
    p.values = float2(0.0, 0.0);
    float3 scale = sqrt(mul(float3(1, 1, 1), rotation * rotation));
    p.turn = quaternion_of(float3x3(rotation[0] / scale, rotation[1] / scale, rotation[2] / scale));
    particles[idx] = p;
}
