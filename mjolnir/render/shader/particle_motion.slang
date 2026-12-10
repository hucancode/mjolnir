// How a particle moves each step: pulled by the force fields, falling by its weight, slowed by
// its drag and aging. Declare particles (read-write), nodes, force_fields and placements (the
// force fields' placements) before including this.
#pragma once

static const float3 GRAVITY = float3(0.0, -9.8, 0.0);

// Advance live particle i by delta_time under the first force_field_count placements; returns
// whether it is still alive.
bool simulate(uint i, float delta_time, uint force_field_count)
{
    float3 p = particles[i].position;
    float3 v = particles[i].velocity;
    for (uint f = 0; f < force_field_count; f++) {
        ForceFieldPlacement placed = placements[f];
        // free rows and destroyed force fields are zero: area_of_effect 0
        ForceField ff = force_fields[placed.force_field];
        if (ff.area_of_effect <= 0.0 || placed.node == 0) { continue; }
        float4x4 ff_world = nodes[placed.node].world_matrix;
        float3 ff_pos = float3(ff_world[0][3], ff_world[1][3], ff_world[2][3]);
        float dist = length(p - ff_pos);
        if (dist > ff.area_of_effect) { continue; }
        float effect = 1.0 - clamp(dist / ff.area_of_effect, 0.0, 1.0);
        float3 dir = (ff_pos - p) / max(dist, 1e-4);
        float3 reference = lerp(float3(0.0, 1.0, 0.0), float3(1.0, 0.0, 0.0), step(0.99, abs(dir.y)));
        float3 tangent = normalize(cross(reference, dir));
        float3 force = dir * ff.strength + tangent * ff.tangent_strength;
        v += force * effect * delta_time;
    }
    v += GRAVITY * particles[i].weight * delta_time;
    // drag bleeds speed off exponentially, so a burst slows down without ever reversing
    v *= exp(-particles[i].drag * delta_time);
    // limit speed (branchless div-by-zero guard)
    float speed = length(v);
    v *= min(speed, 50.0) / max(speed, 1e-6);
    particles[i].velocity = v;
    particles[i].position = p + v * delta_time;
    float life = particles[i].life - delta_time;
    particles[i].life = life;
    return life > 0.0;
}
