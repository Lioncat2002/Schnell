package sim

import "core:math/rand"

TreeType :: enum u8 { Oak, Birch, Pine, Willow, Cactus }

TREE_VARIANTS :: 6 // meshes pre-generated per tree type; spawns pick one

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