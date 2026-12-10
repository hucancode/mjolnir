// Noise for shaders: hash_u32 and random01 give the same values as geometry/noise.odin for the same
// inputs, plus value_noise and fbm over them.
#pragma once

uint hash_u32(uint x)
{
    uint h = x;
    h ^= h >> 16;
    h *= 0x7feb352du;
    h ^= h >> 15;
    h *= 0x846ca68bu;
    h ^= h >> 16;
    return h;
}

float random01(uint seed, uint k)
{
    return float(hash_u32(seed ^ hash_u32(k)) >> 8) / 16777216.0;
}

float noise_corner(float3 cell, int3 d, uint seed)
{
    int3 c = int3(cell) + d;
    uint x = (uint(c.x) * 73856093u) ^ (uint(c.y) * 19349663u) ^ (uint(c.z) * 83492791u);
    return random01(seed, x) * 2.0 - 1.0;
}

// smooth noise in [-1, 1]: random values at the integer lattice, blended with a quintic fade
float value_noise(float3 p, uint seed)
{
    float3 cell = floor(p);
    float3 f = p - cell;
    float3 fade = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float x00 = lerp(noise_corner(cell, int3(0, 0, 0), seed), noise_corner(cell, int3(1, 0, 0), seed), fade.x);
    float x10 = lerp(noise_corner(cell, int3(0, 1, 0), seed), noise_corner(cell, int3(1, 1, 0), seed), fade.x);
    float x01 = lerp(noise_corner(cell, int3(0, 0, 1), seed), noise_corner(cell, int3(1, 0, 1), seed), fade.x);
    float x11 = lerp(noise_corner(cell, int3(0, 1, 1), seed), noise_corner(cell, int3(1, 1, 1), seed), fade.x);
    return lerp(lerp(x00, x10, fade.y), lerp(x01, x11, fade.y), fade.z);
}

// octaves of value_noise, each twice the frequency and half the amplitude of the last, in [-1, 1]
float fbm(float3 p, int octaves, uint seed)
{
    float sum = 0.0;
    float amplitude = 1.0;
    float total = 0.0;
    float3 q = p;
    for (int octave = 0; octave < octaves; octave++) {
        sum += amplitude * value_noise(q, seed + uint(octave));
        total += amplitude;
        amplitude *= 0.5;
        q *= 2.0;
    }
    return total > 0.0 ? sum / total : 0.0;
}
