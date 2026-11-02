package game

BlockID :: enum u8 {
    Air = 0, Grass, Dirt, Sand, Stone, Water, Snow, Mossy_Stone,
    // tree blocks, used by the tree generator
    Wood, Birch_Wood, Birch_Bark, Leaves, Leaves_Dark, Birch_Leaves, Pine_Leaves, Willow_Leaves, Cactus,
}

VoxelGrid :: struct {
    width, height, depth: int, // X, Y, Z sizes
    blocks: []BlockID,
}

voxel_grid_init :: proc(width, height, depth: int) -> VoxelGrid {
    g := VoxelGrid{width = width, height = height, depth = depth}
    g.blocks = make([]BlockID, width * height * depth)
    return g
}

voxel_grid_index :: proc(g: VoxelGrid, x, y, z: int) -> int {
    return x + y * g.width + z * g.width * g.height
}

voxel_get_floor :: proc(g: VoxelGrid, x, z: int)->int{
    for y:=g.height-1; y>=0; y-=1 {
        if voxel_grid_get(g, x, y, z) != .Air {
            return y+1// 1 block above the top solid block
        }
    }
    return 0
}

// like voxel_get_floor, but water doesn't count (the player wades through it)
voxel_get_ground :: proc(g: VoxelGrid, x, z: int) -> int {
    for y:=g.height-1; y>=0; y-=1 {
        id := voxel_grid_get(g, x, y, z)
        if id != .Air && id != .Water {
            return y+1
        }
    }
    return 0
}

voxel_grid_get :: proc(g: VoxelGrid, x, y, z: int) -> BlockID {
    if x < 0 || x >= g.width || y < 0 || y >= g.height || z < 0 || z >= g.depth {
        return .Air
    }
    return g.blocks[voxel_grid_index(g, x, y, z)]
}

voxel_grid_set :: proc(g: ^VoxelGrid, x, y, z: int, id: BlockID) {
    g.blocks[voxel_grid_index(g^, x, y, z)] = id
}

// Build the grid straight from your existing heightmap function
voxel_grid_from_heightmap :: proc(width, depth, max_height: int) -> VoxelGrid {
    g := voxel_grid_init(width, max_height, depth)

    for x in 0..<width {
        for z in 0..<depth {
            n := fbm_noise_2d(f64(x), f64(z), 4, 1)
            h := int((f32(n) + 1) * 0.5 * f32(max_height)) + 1

            for y in 0..<h {
                id := BlockID.Dirt
                if y == h - 1 do id = .Grass // only the top block is grass
                voxel_grid_set(&g, x, y, z, id)
            }
        }
    }
    return g
}

// world generation lives in world_gen.odin

surface_block_for_biome :: proc(biome: BiomeType) -> BlockID {
    switch biome {
    case .Desert, .Ocean:  return .Sand
    case .Tundra:  return .Snow
    case .Swamp:   return .Dirt
    case .Plains, .Forest: return .Grass
    }
    return .Grass
}

subsurface_block_for_biome :: proc(biome: BiomeType) -> BlockID {
    #partial switch biome {
    case .Desert: return .Sand // sand often goes a few blocks deep too
    case .Tundra: return .Stone
    case: return .Dirt
    }
}