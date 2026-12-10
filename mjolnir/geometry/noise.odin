package geometry

// hash_u32 mixes x into a well spread 32-bit value (lowbias32).
hash_u32 :: proc "contextless" (x: u32) -> u32 {
  h := x
  h ~= h >> 16
  h *= 0x7feb352d
  h ~= h >> 15
  h *= 0x846ca68b
  h ~= h >> 16
  return h
}

// random01 is a value in [0, 1) drawn from seed and k: the same pair always gives the same value.
random01 :: proc "contextless" (seed, k: u32) -> f32 {
  return f32(hash_u32(seed ~ hash_u32(k)) >> 8) / f32(1 << 24)
}
