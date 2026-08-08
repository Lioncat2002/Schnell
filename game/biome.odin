package game

BiomeType :: enum u8 { Plains, Desert, Forest, Tundra, Swamp }

get_temperature :: proc(x, z: int) -> f32 {
    return fbm_noise_2d(f64(x) * 0.3, f64(z) * 0.3, 3, 100) // different seed & lower frequency than terrain
}

get_moisture :: proc(x, z: int) -> f32 {
    return fbm_noise_2d(f64(x) * 0.3, f64(z) * 0.3, 3, 200) // different seed again
}

classify_biome :: proc(temp, moisture: f32) -> BiomeType {
    // temp, moisture roughly -1..1
    switch {
    case temp > 0.3 && moisture < -0.2:
        return .Desert
    case temp > 0.3 && moisture >= -0.2:
        return .Plains
    case temp < -0.3:
        return .Tundra
    case moisture > 0.4:
        return .Swamp
    case:
        return .Forest
    }
}