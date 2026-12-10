// Advances every live particle and appends it to its blend's alive list, whose header is the
// indirect draw: Vulkan draws one instance per live particle, growing vertex_count with one
// atomic per group and list; wgpu grows the instance count (word 1) the same way, the vertex
// count stays six. List l starts at word l * (4 + capacity).
#include "common.slang"
#include "particle_common.slang"

SCENE_BUFFER(Node, nodes, 1, 0)
SCENE_BUFFER(ForceField, force_fields, 7, 1)
SCENE_BUFFER_RW(Particle, particles, 8, 2)
// the indirect draw (vertex count, instance count, first vertex, first instance), then the
// alive particles' indices
#if BACKEND_WGPU
[vk::binding(3, 0)] RWStructuredBuffer<Atomic<uint>> alive_words;
#else
[vk::binding(9, 0)] RWStructuredBuffer<Atomic<uint>> alive_words;
#endif
SCENE_BUFFER(ForceFieldPlacement, placements, 20, 4)

struct ParticleSystemParams {
    uint emitter_placement_count;
    uint force_field_placement_count;
    float delta_time;
    uint frame_counter;
    uint emit_total;
    uint emit_cursor;
    uint capacity;
}
PUSH_BLOCK(ParticleSystemParams, params)

#include "particle_motion.slang"

static const uint LISTS = 2;

// live particles of this group per list, appended to the lists with one global atomic per group
// and list
groupshared Atomic<uint> group_alive[LISTS];
groupshared uint group_first[LISTS];

[shader("compute")]
[numthreads(256, 1, 1)]
void main(uint3 gid : SV_DispatchThreadID, uint local : SV_GroupIndex)
{
    uint i = gid.x;
    if (local < LISTS) {
        group_alive[local].store(0);
    }
    GroupMemoryBarrierWithGroupSync();
    bool live = i < params.capacity && particles[i].life > 0.0;
    uint slot = 0;
    uint list = 0;
    if (live) {
        live = simulate(i, params.delta_time, params.force_field_placement_count);
        list = min(particles[i].list, LISTS - 1);
        if (live) {
            slot = group_alive[list].add(1);
        }
    }
    GroupMemoryBarrierWithGroupSync();
    if (local < LISTS) {
        uint base = local * (4 + params.capacity);
#if BACKEND_WGPU
        group_first[local] = alive_words[base + 1].add(group_alive[local].load());
#else
        group_first[local] = alive_words[base].add(group_alive[local].load());
#endif
    }
    GroupMemoryBarrierWithGroupSync();
    if (live) {
        alive_words[list * (4 + params.capacity) + 4 + group_first[list] + slot].store(i);
    }
}
