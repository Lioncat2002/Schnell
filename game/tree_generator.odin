package game

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "../src"
import "game_components"

TreeType :: game_components.TreeType

TREE_VOXEL_SIZE :: 1   // world units per tree voxel; 1 = same resolution as the terrain blocks
TREE_VARIANTS   :: 6   // meshes pre-generated per tree type

// every placed tree shares one of these models instead of uploading its own mesh
tree_models: [TreeType][TREE_VARIANTS]src.Model
tree_models_ready: bool

tree_models_init :: proc(seed: u64) {
    if tree_models_ready do tree_models_destroy()

    for type in TreeType {
        for v in 0..<TREE_VARIANTS {
            mesh := generate_tree_mesh(type, seed + u64(type) * 1000 + u64(v))
            tree_models[type][v] = src.model_init(mesh.vertices, mesh.indices)
            delete(mesh.vertices)
            delete(mesh.indices)
        }
    }
    tree_models_ready = true
}

tree_models_destroy :: proc() {
    for type in TreeType {
        for v in 0..<TREE_VARIANTS {
            src.model_destroy(&tree_models[type][v])
        }
    }
    tree_models_ready = false
}

// builds the tree as voxels, greedy meshes it, then centers the trunk voxel on the origin
// with the base at y=0 and scales voxels to TREE_VOXEL_SIZE.
// trees are placed at block centers, so the trunk voxel lands exactly on the block it grows from
generate_tree_mesh :: proc(type: TreeType, seed: u64) -> MeshData {
    grid := generate_tree_grid(type, seed)
    defer delete(grid.blocks)

    mesh := greedy_mesh_volume(grid)

    cx := tree_center(grid)
    cz := tree_center(grid)
    for i := 0; i < len(mesh.vertices); i += 9 {
        mesh.vertices[i+0] = (mesh.vertices[i+0] - cx) * TREE_VOXEL_SIZE
        mesh.vertices[i+1] =  mesh.vertices[i+1]       * TREE_VOXEL_SIZE
        mesh.vertices[i+2] = (mesh.vertices[i+2] - cz) * TREE_VOXEL_SIZE
    }
    return mesh
}

generate_tree_grid :: proc(type: TreeType, seed: u64) -> VoxelGrid {
    // same seed => same tree
    state := rand.create(seed)
    context.random_generator = rand.default_random_generator(&state)

    switch type {
    case .Oak:    return generate_oak()
    case .Birch:  return generate_birch()
    case .Pine:   return generate_pine()
    case .Willow: return generate_willow()
    case .Cactus: return {}//generate_cactus()
    }
    return {}
}

// --- tree shapes (all units are tree voxels) ---
// trunks run through the center of the middle voxel column, so a radius 0.9 line is exactly 1 voxel wide.
// thin parts use at least 0.9 (gap-free lines) and leaf clumps at least ~1.5 so they don't vanish

// center of the middle voxel column; trunks grow here
tree_center :: proc(g: VoxelGrid) -> f32 {
    return f32(g.width / 2) + 0.5
}

generate_oak :: proc() -> VoxelGrid {
    g := voxel_grid_init(15, 19, 15)          // fits 10 wide x 16 tall with margin
    c := tree_center(g)
    h := f32(10 + rand.int_max(2))            // trunk 10–11
    top := [3]f32{c, h, c}

    tree_line(&g, {c, 0, c}, top, 1.2, .Wood) // 1.5 = solid 3x3 trunk

    // branches leave the upper trunk and each end in a leaf clump
    branches := 2 + rand.int_max(3)
    for i in 0..<branches {
        angle := f32(i) / f32(branches) * math.TAU + rand.float32_range(-0.4, 0.4)
        start := [3]f32{c, h * rand.float32_range(0.6, 0.9), c}
        length := rand.float32_range(1.5, 2)
        end := start + {math.cos(angle) * length, rand.float32_range(1, 2), math.sin(angle) * length}

        tree_line(&g, start, end, 0.9, .Wood)
        r := rand.float32_range(2.5, 3)       // length + r <= 5, so width stays <= 10
        tree_blob(&g, end, {r, r, r}, .Leaves, .Leaves_Dark)
    }
    tree_blob(&g, top + {0, 0.5, 0}, {5, 4.5, 5}, .Leaves, .Leaves_Dark) // 10 wide; top at h + 5 = 15–16
    return g
}

generate_birch :: proc() -> VoxelGrid {
    g := voxel_grid_init(13, 19, 13)          // fits 11 wide x 16 tall with margin
    c := tree_center(g)
    h := f32(10 + rand.int_max(2))            // trunk 10–11

    tree_line(&g, {c, 0, c}, {c, h, c}, 0.9, .Birch_Wood)

    // dark bark marks on the white trunk (higher chance than before: the trunk has far fewer voxels now)
    for &b in g.blocks {
        if b == .Birch_Wood && rand.float32() < 0.25 do b = .Birch_Bark
    }

    // tall narrow canopy with a couple of side clumps; top at h*0.8 + 1.5 + 5.5 = 15–16
    canopy := [3]f32{c, h * 0.8 + 1.5, c}
    tree_blob(&g, canopy, {3.5, 5.5, 3.5}, .Birch_Leaves, .Leaves)
    for _ in 0..<2 {
        angle := rand.float32() * math.TAU
        p := canopy + {math.cos(angle) * 2, rand.float32_range(-2, 1), math.sin(angle) * 2}
        tree_blob(&g, p, {2.5, 2.5, 2.5}, .Birch_Leaves, .Leaves) // offset 2 + r 2.5 keeps width <= 11
    }
    return g
}

generate_pine :: proc() -> VoxelGrid {
    g := voxel_grid_init(13, 18, 13)          // fits 11 wide x 16 tall with margin
    c := tree_center(g)
    h := f32(13 + rand.int_max(2))            // trunk 13–14, tip at 15–16
    top := h + 1
    max_r := rand.float32_range(3.8, 4.2)     // widest tier radius ~5, so width <= 11

    tree_line(&g, {c, 0, c}, {c, h, c}, 0.9, .Wood)

    // one-voxel-thick tiers every 2 blocks, shrinking towards the top
    y0 := f32(2 + rand.int_max(2)) + 0.5
    for y := y0; y < top; y += 2 {
        t := (y - y0) / (top - y0)
        r := max_r * (1 - t) + 0.8
        tree_blob(&g, {c, y, c}, {r, 0.6, r}, .Pine_Leaves)
    }
    tree_line(&g, {c, top - 0.5, c}, {c, top + 0.5, c}, 0.9, .Pine_Leaves, replace = false)
    return g
}

generate_willow :: proc() -> VoxelGrid {
    g := voxel_grid_init(13, 19, 13)          // fits 11 wide x 16 tall with margin
    c := tree_center(g)
    h := f32(10 + rand.int_max(2))            // trunk 10–11
    lean := [2]int{rand.int_max(3) - 1, rand.int_max(3) - 1} // leans up to 1 block, staying on voxel centers
    top := [3]f32{c + f32(lean.x), h, c + f32(lean.y)}

    // straight first block so the base stays 1 wide, then lean
    tree_line(&g, {c, 0, c}, {c, 1, c}, 0.9, .Wood)
    tree_line(&g, {c, 1, c}, top, 0.9, .Wood)

    // dome top at h + 1.5 + 3 = 15–16; radius 4 + lean 1 keeps width <= 11
    dome := top + {0, 1.5, 0}
    dome_r := [3]f32{4, 3, 4}
    tree_blob(&g, dome, dome_r, .Willow_Leaves, .Leaves)

    // single-voxel strands hanging from the underside of the dome
    for _ in 0..<10 {
        angle := rand.float32() * math.TAU
        d := rand.float32_range(1.5, 3.5)
        x := math.floor(dome.x + math.cos(angle) * d) + 0.5
        z := math.floor(dome.z + math.sin(angle) * d) + 0.5
        bottom := dome.y - 0.5
        length := f32(3 + rand.int_max(5))
        tree_line(&g, {x, bottom, z}, {x, max(bottom - length, 0.5), z}, 0.5, .Willow_Leaves, replace = false)
    }
    return g
}

generate_cactus :: proc() -> VoxelGrid {
    g := voxel_grid_init(13, 18, 13)          // fits 11 wide x 16 tall with margin
    c := tree_center(g)
    h := f32(15 + rand.int_max(2))            // 15–16 tall

    // radius 1.5 = solid 3x3; the line stops 1.5 short since the rounded end adds that much
    tree_line(&g, {c, 0, c}, {c, h - 1.5, c}, 1.5, .Cactus)

    // arms go sideways then up; a second arm always points the opposite way
    dirs := [4][3]f32{{1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}}
    first := rand.int_max(4)
    arms := rand.int_max(3)
    for i in 0..<arms {
        dir := dirs[i == 0 ? first : first ~ 1] // first ~ 1 flips +x<->-x and +z<->-z
        start := [3]f32{c, f32(5 + rand.int_max(4)) + 0.5, c}
        elbow := start + dir * 4               // 4 out + 1 radius = 5 each side, width <= 11
        tree_line(&g, start, elbow, 1.5, .Cactus)
        tree_line(&g, elbow, elbow + {0, f32(3 + rand.int_max(4)), 0}, 1.5, .Cactus)
    }
    return g
}

// --- voxel drawing helpers ---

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
