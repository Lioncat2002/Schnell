package noise

import "core:math"
import "core:math/linalg"

// evil math to generate a random point
worley_cell_point :: proc(cell_x, cell_z: int, seed: int) -> [2]f32 {
    h := u32(cell_x * 374761393 + cell_z * 668265263 + seed * 2147483647)
    h = (h ~ (h >> 13)) * 1274126177
    h = h ~ (h >> 16)

    fx := f32(h & 0xFFFF) / f32(0xFFFF)
    fz := f32((h >> 16) & 0xFFFF) / f32(0xFFFF)

    return [2]f32{f32(cell_x) + fx, f32(cell_z) + fz}
}

worley_noise_2d :: proc(x, z: f32, seed: int) -> f32 {
    cell_x := int(math.floor(x))
    cell_z := int(math.floor(z))

    min_dist := max(f32)

    for dx in -1..=1 {
        for dz in -1..=1 {
            neighbor_x := cell_x + dx
            neighbor_z := cell_z + dz

            point := worley_cell_point(neighbor_x, neighbor_z, seed)
            d := linalg.length([2]f32{x, z} - point)

            if d < min_dist {
                min_dist = d
            }
        }
    }

    return min_dist
}