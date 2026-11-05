package sim

import "core:math"
import "core:math/rand"

// trees are stamped into the chunk blocks (sim/world.odin), so the server knows them and they collide.
// every variant of every type is built once into tree_templates; the game and the server must build them
// from the same TREE_SEED, or their worlds differ.

TreeType :: enum u8 { Oak, Birch, Pine, Willow, Cactus }

TREE_VARIANTS :: 6  // templates built per tree type; each stamped tree picks one
TREE_SEED     :: 57 // shapes of the variants

tree_templates: [TreeType][TREE_VARIANTS]VoxelGrid
tree_templates_ready: bool

// builds every tree template. call once at startup, before generating chunks (and before chunk worker
// threads start: they only read the templates)
tree_templates_init :: proc(seed: u64 = TREE_SEED) {
    for type in TreeType {
        for v in 0..<TREE_VARIANTS {
            delete(tree_templates[type][v].blocks)
            tree_templates[type][v] = generate_tree_grid(type, seed + u64(type) * 1000 + u64(v))
        }
    }
    tree_templates_ready = true
}

// picks a tree type for the biome; ok=false leaves the spot empty, which sets per-biome density
tree_type_for_biome :: proc(biome: BiomeType) -> (type: TreeType, ok: bool) {
    r := rand.float32()
    switch biome {
    case .Forest: // dense
        if r < 0.40 do return .Oak, true
        if r < 0.65 do return .Birch, true
        if r < 0.80 do return .Pine, true
    case .Plains: // scattered
        if r < 0.03 do return .Oak, true
        if r < 0.05 do return .Birch, true
    case .Tundra:
        if r < 0.12 do return .Pine, true
    case .Swamp:
        if r < 0.15 do return .Willow, true
    case .Desert:
        if r < 0.03 do return .Cactus, true
    case .Ocean:
        fallthrough
    }
    return {}, false
}

// copies a template into g with its trunk column at (x, z) and its base at y; never overwrites
// existing blocks, so ground and other trees stay as they are
stamp_tree :: proc(g: ^VoxelGrid, template: ^VoxelGrid, x, y, z: int) {
    ox := x - template.width / 2
    oz := z - template.depth / 2
    for tz in 0..<template.depth {
        for ty in 0..<template.height {
            for tx in 0..<template.width {
                b := voxel_grid_get(template^, tx, ty, tz)
                if b != .Air do tree_set(g, ox + tx, y + ty, oz + tz, b, replace = false)
            }
        }
    }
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

// --- tree shapes (all units are tree voxels = blocks) ---
// trunks run through the center of the middle voxel column, so a radius 0.9 line is exactly 1 voxel wide.
// thin parts use at least 0.9 (gap-free lines) and leaf clumps at least ~1.5 so they don't vanish

// center of the middle voxel column; trunks grow here
tree_center :: proc(g: VoxelGrid) -> f32 {
    return f32(g.width / 2) + 0.5
}

generate_oak :: proc() -> VoxelGrid {
    g := voxel_grid_init(11, 10, 11)
    c := tree_center(g)
    h := f32(4 + rand.int_max(2))
    top := [3]f32{c, h, c}

    tree_line(&g, {c, 0, c}, top, 1.2, .Wood)

    // branches leave the upper trunk and each end in a leaf clump
    branches := 2 + rand.int_max(3)
    for i in 0..<branches {
        angle := f32(i) / f32(branches) * math.TAU + rand.float32_range(-0.4, 0.4)
        start := [3]f32{c, h * rand.float32_range(0.6, 0.9), c}
        length := rand.float32_range(1.6, 1.8)
        end := start + {math.cos(angle) * length, rand.float32_range(0.6, 1.2), math.sin(angle) * length}

        tree_line(&g, start, end, 0.9, .Wood)
        r := rand.float32_range(1.5, 2)
        tree_blob(&g, end, {r, r, r}, .Leaves, .Leaves_Dark)
    }
    tree_blob(&g, top + {0, 0.5, 0}, {4, 4, 4}, .Leaves, .Leaves_Dark)
    return g
}

generate_birch :: proc() -> VoxelGrid {
    g := voxel_grid_init(9, 10, 9)
    c := tree_center(g)
    h := f32(4 + rand.int_max(2))

    tree_line(&g, {c, 0, c}, {c, h, c}, 0.9, .Birch_Wood)

    // dark bark marks on the white trunk (higher chance than before: the trunk has far fewer voxels now)
    for &b in g.blocks {
        if b == .Birch_Wood && rand.float32() < 0.25 do b = .Birch_Bark
    }

    // tall narrow canopy with a couple of side clumps
    canopy := [3]f32{c, h * 0.8 + 0.5, c}
    tree_blob(&g, canopy, {1.5, 2.5, 1.5}, .Birch_Leaves, .Leaves)
    for _ in 0..<2 {
        angle := rand.float32() * math.TAU
        p := canopy + {math.cos(angle) * 1.2, rand.float32_range(-1, 0.5), math.sin(angle) * 1.2}
        tree_blob(&g, p, {1.3, 1.3, 1.3}, .Birch_Leaves, .Leaves)
    }
    return g
}

generate_pine :: proc() -> VoxelGrid {
    g := voxel_grid_init(9, 10, 9)
    c := tree_center(g)
    h := f32(5 + rand.int_max(2))
    top := h + 1
    max_r := rand.float32_range(2, 2.5)

    tree_line(&g, {c, 0, c}, {c, h, c}, 0.9, .Wood)

    // one-voxel-thick tiers every 2 blocks, shrinking towards the top
    y0 := f32(1 + rand.int_max(2)) + 0.5
    for y := y0; y < top; y += 2 {
        t := (y - y0) / (top - y0)
        r := max_r * (1 - t) + 0.8
        tree_blob(&g, {c, y, c}, {r, 0.6, r}, .Pine_Leaves)
    }
    tree_line(&g, {c, top - 0.5, c}, {c, top + 0.5, c}, 0.9, .Pine_Leaves, replace = false)
    return g
}

generate_willow :: proc() -> VoxelGrid {
    g := voxel_grid_init(9, 7, 9)
    c := tree_center(g)
    h := f32(2 + rand.int_max(2))
    lean := [2]int{rand.int_max(3) - 1, rand.int_max(3) - 1} // leans up to 1 block, staying on voxel centers
    top := [3]f32{c + f32(lean.x), h, c + f32(lean.y)}

    // straight first block so the base stays 1 wide, then lean
    tree_line(&g, {c, 0, c}, {c, 1, c}, 0.9, .Wood)
    tree_line(&g, {c, 1, c}, top, 0.9, .Wood)

    dome := top + {0, 1, 0}
    dome_r := [3]f32{2.5, 1.2, 2.5}
    tree_blob(&g, dome, dome_r, .Willow_Leaves, .Leaves)

    // single-voxel strands hanging from the underside of the dome
    for _ in 0..<10 {
        angle := rand.float32() * math.TAU
        d := rand.float32_range(1, 2.2)
        x := math.floor(dome.x + math.cos(angle) * d) + 0.5
        z := math.floor(dome.z + math.sin(angle) * d) + 0.5
        bottom := dome.y - 0.5
        length := f32(1 + rand.int_max(2))
        tree_line(&g, {x, bottom, z}, {x, max(bottom - length, 0.5), z}, 0.5, .Willow_Leaves, replace = false)
    }
    return g
}

generate_cactus :: proc() -> VoxelGrid {
    g := voxel_grid_init(5, 6, 5)
    c := tree_center(g)
    h := f32(3 + rand.int_max(2))

    tree_line(&g, {c, 0, c}, {c, h - 0.5, c}, 0.5, .Cactus)

    // arms go sideways then up; a second arm always points the opposite way
    dirs := [4][3]f32{{1, 0, 0}, {-1, 0, 0}, {0, 0, 1}, {0, 0, -1}}
    first := rand.int_max(4)
    arms := rand.int_max(3)
    for i in 0..<arms {
        dir := dirs[i == 0 ? first : first ~ 1] // first ~ 1 flips +x<->-x and +z<->-z
        start := [3]f32{c, 1.5, c}
        elbow := start + dir
        tree_line(&g, start, elbow, 0.5, .Cactus)
        tree_line(&g, elbow, elbow + {0, f32(1 + rand.int_max(2)), 0}, 0.5, .Cactus)
    }
    return g
}
