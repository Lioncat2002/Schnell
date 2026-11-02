package sim

import "core:math/linalg"
import "core:math/rand"

// voxel drawing helpers, used by boulders here and by the tree shapes in the game

// bounds-checked set; with replace=false only empty voxels are filled (so leaves never eat wood)
tree_set :: proc(g: ^VoxelGrid, x, y, z: int, id: BlockID, replace := true) {
    if x < 0 || x >= g.width || y < 0 || y >= g.height || z < 0 || z >= g.depth do return
    if !replace && voxel_grid_get(g^, x, y, z) != .Air do return
    voxel_grid_set(g, x, y, z, id)
}

// fills every voxel whose center is within r of p
tree_ball :: proc(g: ^VoxelGrid, p: [3]f32, r: f32, id: BlockID, replace := true) {
    for x in int(p.x - r) - 1 ..= int(p.x + r) + 1 {
        for y in int(p.y - r) - 1 ..= int(p.y + r) + 1 {
            for z in int(p.z - r) - 1 ..= int(p.z + r) + 1 {
                d := [3]f32{f32(x), f32(y), f32(z)} + 0.5 - p
                if linalg.dot(d, d) <= r * r do tree_set(g, x, y, z, id, replace)
            }
        }
    }
}

// thick line of voxels from a to b, used for trunks and branches.
// r >= 0.9 keeps the line gap-free (a voxel center is always within ~0.87 of any point)
tree_line :: proc(g: ^VoxelGrid, a, b: [3]f32, r: f32, id: BlockID, replace := true) {
    steps := int(linalg.length(b - a) * 2) + 1
    for i in 0..=steps {
        tree_ball(g, linalg.lerp(a, b, f32(i) / f32(steps)), r, id, replace)
    }
}

// ellipsoid of leaves; voxels near the surface are randomly dropped for a ragged edge,
// and alt_id (if set) is mixed in for two-tone foliage
tree_blob :: proc(g: ^VoxelGrid, c, r: [3]f32, id: BlockID, alt_id := BlockID.Air) {
    for x in int(c.x - r.x) - 1 ..= int(c.x + r.x) + 1 {
        for y in int(c.y - r.y) - 1 ..= int(c.y + r.y) + 1 {
            for z in int(c.z - r.z) - 1 ..= int(c.z + r.z) + 1 {
                d := ([3]f32{f32(x), f32(y), f32(z)} + 0.5 - c) / r
                dist := linalg.dot(d, d)
                if dist > 1 do continue
                if dist > 0.85 && rand.float32() < 0.25 do continue // ragged edge; kept light since clumps are only a few voxels across

                block := id
                if alt_id != .Air && rand.float32() < 0.3 do block = alt_id
                tree_set(g, x, y, z, block, replace = false)
            }
        }
    }
}
