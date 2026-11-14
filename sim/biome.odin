package sim

import "../engine/noise"
import "core:math"
import "core:math/linalg"
BiomeType :: enum u8 { Plains, Desert, Forest, Tundra, Swamp, Ocean }

get_temperature :: proc(x, z: int, seed: int) -> f32 {
    return fbm_noise_2d(f64(x) * 0.3, f64(z) * 0.3, 3, i64(seed)) // different seed & lower frequency than terrain
}

get_moisture :: proc(x, z: int, seed: int) -> f32 {
    return fbm_noise_2d(f64(x) * 0.3, f64(z) * 0.3, 3, i64(seed)) // different seed again
}

biome_id_by_nearest_cell :: proc(x, z: f32, seed: int, biome_count: int) -> int {
    cell_x := int(math.floor(x))
    cell_z := int(math.floor(z))

    min_dist := max(f32)
    owning_cell: [2]int

    for dx in -1..=1 {
        for dz in -1..=1 {
            neighbor_x := cell_x + dx
            neighbor_z := cell_z + dz
            point := noise.worley_cell_point(neighbor_x, neighbor_z, seed)
            d := linalg.length([2]f32{x, z} - point)
            if d < min_dist {
                min_dist = d
                owning_cell = {neighbor_x, neighbor_z}
            }
        }
    }

    // hash the OWNING CELL's coordinates to deterministically pick a biome index
    h := u32(owning_cell.x * 92837111 + owning_cell.y * 689287499 + seed)
    return int(h % 25)//u32(biome_count))
}

get_biome :: proc(x, z: int, seed: int) -> BiomeType {
    cell_size :: 110.0 // world units per Worley cell — controls biome region size
    region_id := biome_id_by_nearest_cell(f32(x) / cell_size, f32(z) / cell_size, seed, 5)

    switch region_id {
    case 0..<7: return .Plains
    case 7..<14: return .Desert
    case 15..<18: return .Forest
    case 19: return .Tundra
    case 20: return .Swamp
    case 21..<25: return .Ocean 
    }
    return .Plains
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