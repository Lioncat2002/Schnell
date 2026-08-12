package game

BlockID :: enum u8 { Air = 0, Grass, Dirt, Sand, Stone, Water, Snow }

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

voxel_grid_from_heightmap_biomed :: proc(width, depth, max_height: int, seed, temp_seed, moisture_seed: int) -> VoxelGrid {
    g := voxel_grid_init(width, max_height, depth)

    for x in 0..<width {
        for z in 0..<depth {
            temp := get_temperature(x, z, temp_seed)
            moisture := get_moisture(x, z, moisture_seed)
            biome := get_biome(x,z, seed)//classify_biome(temp, moisture)  //get_biome(x, z)

            n := fbm_noise_2d(f64(x), f64(z), 4, i64(seed))
            base_h := int((f32(n) + 1) * 0.5 * f32(max_height)) + 1

            // biomes can also modify HEIGHT, not just block type
            h := base_h
            h = clamp(h, 1, max_height)
            switch biome {
            case .Desert:  h = base_h - 1        // flatter, lower dunes
            case .Tundra:  h = base_h + 2         // slightly higher, jagged
            case .Plains, .Forest, .Swamp: // unchanged
            }
            h = max(h, 1)
            h = clamp(h, 1, max_height)

            for y in 0..<h {
                id: BlockID
                if y == h - 1 {
                    id = surface_block_for_biome(biome)
                } else {
                    id = subsurface_block_for_biome(biome)
                }
                voxel_grid_set(&g, x, y, z, id)
            }
        }
    }
    return g
}

surface_block_for_biome :: proc(biome: BiomeType) -> BlockID {
    switch biome {
    case .Desert:  return .Sand
    case .Tundra:  return .Snow
    case .Swamp:   return .Dirt
    case .Plains, .Forest: return .Grass
    }
    return .Grass
}

subsurface_block_for_biome :: proc(biome: BiomeType) -> BlockID {
    #partial switch biome {
    case .Desert: return .Sand // sand often goes a few blocks deep too
    case .Tundra: return .Snow
    case: return .Dirt
    }
}