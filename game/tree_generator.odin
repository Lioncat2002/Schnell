package game

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "../src"
import "game_components"

TreeType :: game_components.TreeType

TREE_VOXEL_SIZE :: 0.2 // world units per tree voxel, same scale as the old tree_v2.glb
TREE_VARIANTS   :: 4   // meshes pre-generated per tree type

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

// builds the tree as voxels, greedy meshes it, then centers the trunk on the origin
// with the base at y=0 and scales voxels down to TREE_VOXEL_SIZE
generate_tree_mesh :: proc(type: TreeType, seed: u64) -> MeshData {
    grid := generate_tree_grid(type, seed)
    defer delete(grid.blocks)

    mesh := greedy_mesh_volume(grid)

    cx := f32(grid.width) * 0.5
    cz := f32(grid.depth) * 0.5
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
    case .Cactus: return generate_cactus()
    }
    return {}
}

// --- tree shapes (all units are tree voxels) ---

generate_oak :: proc() -> VoxelGrid {
    g := voxel_grid_init(24, 30, 24)
    c := f32(g.width) * 0.5
    h := f32(12 + rand.int_max(6))
    top := [3]f32{c, h, c}

    tree_line(&g, {c, 0, c}, top, 1.8, .Wood)

    // branches leave the upper trunk and each end in a leaf clump
    branches := 3 + rand.int_max(3)
    for i in 0..<branches {
        angle := f32(i) / f32(branches) * math.TAU + rand.float32_range(-0.4, 0.4)
        start := [3]f32{c, h * rand.float32_range(0.6, 0.9), c}
        length := rand.float32_range(3, 5)
        end := start + {math.cos(angle) * length, rand.float32_range(3, 6), math.sin(angle) * length}

        tree_line(&g, start, end, 1.0, .Wood)
        r := rand.float32_range(3, 4)
        tree_blob(&g, end, {r, r * 0.75, r}, .Leaves, .Leaves_Dark)
    }
    tree_blob(&g, top + {0, 2, 0}, {6, 5, 6}, .Leaves, .Leaves_Dark)
    return g
}

generate_birch :: proc() -> VoxelGrid {
    g := voxel_grid_init(16, 36, 16)
    c := f32(g.width) * 0.5
    h := f32(18 + rand.int_max(8))

    tree_line(&g, {c, 0, c}, {c, h, c}, 1.0, .Birch_Wood)

    // dark bark marks on the white trunk
    for &b in g.blocks {
        if b == .Birch_Wood && rand.float32() < 0.12 do b = .Birch_Bark
    }

    // tall narrow canopy with a couple of side clumps
    canopy := [3]f32{c, h * 0.8 + 2, c}
    tree_blob(&g, canopy, {4, h * 0.25 + 4, 4}, .Birch_Leaves, .Leaves)
    for _ in 0..<2 {
        angle := rand.float32() * math.TAU
        p := canopy + {math.cos(angle) * 3, rand.float32_range(-4, 2), math.sin(angle) * 3}
        tree_blob(&g, p, {3, 3, 3}, .Birch_Leaves, .Leaves)
    }
    return g
}

generate_pine :: proc() -> VoxelGrid {
    g := voxel_grid_init(20, 44, 20)
    c := f32(g.width) * 0.5
    h := f32(26 + rand.int_max(9))
    top := h + 3
    max_r := rand.float32_range(7, 8)

    tree_line(&g, {c, 0, c}, {c, h, c}, 1.0, .Wood)

    // stacked flat tiers that shrink towards the top
    y0 := f32(6 + rand.int_max(3))
    for y := y0; y < top; y += 3 {
        t := (y - y0) / (top - y0)
        r := max_r * (1 - t) + 1
        tree_blob(&g, {c, y, c}, {r, 1.6, r}, .Pine_Leaves)
    }
    tree_line(&g, {c, top - 2, c}, {c, top + 2, c}, 1.0, .Pine_Leaves, replace = false)
    return g
}

generate_willow :: proc() -> VoxelGrid {
    g := voxel_grid_init(28, 30, 28)
    c := f32(g.width) * 0.5
    h := f32(10 + rand.int_max(4))
    top := [3]f32{c + rand.float32_range(-3, 3), h, c + rand.float32_range(-3, 3)} // leaning trunk

    tree_line(&g, {c, 0, c}, top, 1.8, .Wood)

    dome := top + {0, 2, 0}
    dome_r := [3]f32{8, 4, 8}
    tree_blob(&g, dome, dome_r, .Willow_Leaves, .Leaves)

    // strands hanging from the underside of the dome
    for _ in 0..<45 {
        angle := rand.float32() * math.TAU
        d := rand.float32_range(2, 7.5)
        x := dome.x + math.cos(angle) * d
        z := dome.z + math.sin(angle) * d
        bottom := dome.y - dome_r.y * math.sqrt(1 - (d / dome_r.x) * (d / dome_r.x))
        length := rand.float32_range(4, 10)
        tree_line(&g, {x, bottom, z}, {x, max(bottom - length, 1), z}, 0.9, .Willow_Leaves, replace = false)
    }
    return g
}

generate_cactus :: proc() -> VoxelGrid {
    g := voxel_grid_init(12, 20, 12)
    c := f32(g.width) * 0.5
    h := f32(10 + rand.int_max(7))

    tree_line(&g, {c, 0, c}, {c, h, c}, 1.0, .Cactus)

    // arms go sideways then up; a second arm always points the opposite way
    dirs := [4][3]f32{{1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}}
    first := rand.int_max(4)
    arms := rand.int_max(3)
    for i in 0..<arms {
        dir := dirs[(first + i * 2) % 4]
        start := [3]f32{c, rand.float32_range(4, h - 4), c}
        elbow := start + dir * rand.float32_range(2, 3)
        tree_line(&g, start, elbow, 1.0, .Cactus)
        tree_line(&g, elbow, elbow + {0, rand.float32_range(3, 6), 0}, 1.0, .Cactus)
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
                if dist > 0.7 && rand.float32() < 0.35 do continue

                block := id
                if alt_id != .Air && rand.float32() < 0.3 do block = alt_id
                tree_set(g, x, y, z, block, replace = false)
            }
        }
    }
}
