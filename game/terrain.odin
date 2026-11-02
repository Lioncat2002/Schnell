package game

import "core:math/noise"
fbm_noise_2d :: proc(x, z: f64, octaves: int, seed: i64) -> f32 {
    total: f32 = 0
    amplitude: f32 = 1
    frequency: f64 = 0.01
    max_value: f32 = 0

    for i in 0..<octaves {
        total += noise.noise_2d(seed, {x * frequency, z * frequency}) * amplitude
        max_value += amplitude
        amplitude *= 0.5
        frequency *= 2.0
    }

    return total / max_value
}
generate_terrain_positions :: proc(size: int, height_scale: f32) -> [dynamic][3]f32 {
    positions: [dynamic][3]f32

    for x in 0..<size {
        for z in 0..<size {
            n := fbm_noise_2d(f64(x), f64(z), 4, 1) // -1..1
            height := int((f32(n) + 1) * 0.5 * height_scale) + 1   // remap to 1..height_scale

            for y in 0..<height {
                append(&positions, [3]f32{f32(x), f32(y), f32(z)})
            }
        }
    }

    return positions
}