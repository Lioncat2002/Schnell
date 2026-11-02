package game_components

// marks a terrain chunk's mesh entity; the chunk's blocks stay in game.Terrain, looked up by coord
TerrainChunk :: struct {
    coord: [2]int,
}
