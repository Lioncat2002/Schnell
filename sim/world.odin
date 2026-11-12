package sim

import "core:math"
import "core:math/linalg"
import "core:math/rand"

// world data shared by the game and the server: chunks of blocks generated from the seed.
// nothing here touches the GPU; the game meshes chunks on top of this, the server only uses the blocks

WORLD_HEIGHT :: 255
WATER_LEVEL  :: 8   // columns lower than this fill with water
CHUNK_SIZE   :: 32  // blocks along x and z per chunk; chunks span the full height
WORLD_CHUNKS :: 5000
BIOME_BLEND_RADIUS :: 24 // how many blocks the height change between two biomes is spread over
// blur_2d runs twice, so a column's blended height depends on biomes up to 2*radius away.
// generating with this much padding gives every chunk the exact same values along shared borders
BIOME_BLEND_PAD :: 2 * BIOME_BLEND_RADIUS

BOULDER_ATTEMPTS_PER_CHUNK :: 3
TREE_ATTEMPTS_PER_CHUNK    :: 5

// how a biome shapes the ground: height = base + amplitude * noise(0..1)
BiomeTerrain :: struct {
	base:      f32,
	amplitude: f32,
}

biome_terrain :: proc(biome: BiomeType) -> BiomeTerrain {
	switch biome {
	case .Plains: return {8.5, 2}  // mostly flat
	case .Desert: return {8.5, 3}  // mostly flat, gentle dunes
	case .Forest: return {8.5, 4}  // rolling hills
	case .Tundra: return {15, 120}   // mountains
	case .Swamp:  return {3.5, 4}  // mostly below WATER_LEVEL
	case .Ocean: return {2,3}
	}
	return {8, 3}
}

// chance that a boulder attempt in this biome produces one
boulder_chance :: proc(biome: BiomeType) -> f32 {
	switch biome {
	case .Plains: return 0.6
	case .Tundra: return 0.7
	case .Forest: return 0.25
	case .Swamp:  return 0.1
	case .Desert: return 0.05
	case .Ocean: return 0
	}
	return 0
}

// a tree stamped into this chunk (its blocks are in Chunk.blocks); kept to tell which tree is which
TreeSpawn :: struct {
	position: [3]f32, // world space, base of the trunk
	type:     TreeType,
	variant:  int,
}

Chunk :: struct {
	seed:      int,       // world seed it was generated with
	coord:     [2]int,
	origin:    [3]f32,    // world position of the chunk's corner
	blocks:    VoxelGrid, // CHUNK_SIZE x WORLD_HEIGHT x CHUNK_SIZE, local coordinates
	trees:     [dynamic]TreeSpawn,
}

Terrain :: struct {
	seed:   int,
	chunks: map[[2]int]^Chunk,
}

// --- block access in world coordinates ---

chunk_coord :: proc(x, z: int) -> [2]int {
	return {math.floor_div(x, CHUNK_SIZE), math.floor_div(z, CHUNK_SIZE)}
}

terrain_column :: proc(t: ^Terrain, x, z: int) -> (c: ^Chunk, lx, lz: int, ok: bool) {
	coord := chunk_coord(x, z)
	c, ok = t.chunks[coord]
	return c, x - coord.x * CHUNK_SIZE, z - coord.y * CHUNK_SIZE, ok
}

// unloaded chunks read as air
terrain_get :: proc(t: ^Terrain, x, y, z: int) -> BlockID {
	c, lx, lz, ok := terrain_column(t, x, z)
	if !ok do return .Air
	return voxel_grid_get(c.blocks, lx, y, lz)
}

terrain_loaded :: proc(t: ^Terrain, x, z: int) -> bool {
	_, _, _, ok := terrain_column(t, x, z)
	return ok
}

// 1 block above the top solid block (water counts)
terrain_get_floor :: proc(t: ^Terrain, x, z: int) -> int {
	c, lx, lz, ok := terrain_column(t, x, z)
	if !ok do return 0
	return voxel_get_floor(c.blocks, lx, lz)
}

// like terrain_get_floor, but water doesn't count (the player wades through it)
terrain_get_ground :: proc(t: ^Terrain, x, z: int) -> int {
	c, lx, lz, ok := terrain_column(t, x, z)
	if !ok do return 0
	return voxel_get_ground(c.blocks, lx, lz)
}

// generates the chunk under world position x, z right now (used when spawning the player)
terrain_ensure_generated :: proc(t: ^Terrain, x, z: int) {
	coord := chunk_coord(x, z)
	if chunk_in_world(coord) &&coord not_in t.chunks do chunk_generate(t, coord)
}

chunk_in_world :: proc(coord: [2]int) -> bool{
	half:: WORLD_CHUNKS/2
	return coord.x>=-half && coord.x < half && coord.y >= -half && coord.y < half
}

// --- generation ---

// stable per-chunk random stream, so the same seed always produces the same chunk
chunk_rng_seed :: proc(seed: int, coord: [2]int, salt: u64) -> u64 {
	h := u64(seed) * 0x9E3779B97F4A7C15
	h ~= u64(coord.x) * 0xBF58476D1CE4E5B9
	h ~= u64(coord.y) * 0x94D049BB133111EB
	h ~= salt
	return h
}

// ground height of one column (1 above the top terrain block, before boulders, trees and structures).
// uses the same formula as chunk_build, with a window just wide enough for the blur to give the same
// value, so it matches the generated chunk exactly without generating it
terrain_height_at :: proc(seed: int, x, z: int) -> int {
	PAD :: BIOME_BLEND_PAD
	N :: 2 * PAD + 1
	base := make([]f32, N * N, context.temp_allocator)
	amp := make([]f32, N * N, context.temp_allocator)
	for j in 0..<N {
		for i in 0..<N {
			terrain := biome_terrain(get_biome(x - PAD + i, z - PAD + j, seed))
			base[i + j * N] = terrain.base
			amp[i + j * N] = terrain.amplitude
		}
	}
	blur_2d(base, N, N, BIOME_BLEND_RADIUS)
	blur_2d(amp, N, N, BIOME_BLEND_RADIUS)
	k := PAD + PAD * N
	return column_height(base[k], amp[k], seed, x, z)
}

// the terrain height formula, shared by chunk_build and terrain_height_at
column_height :: proc(base, amp: f32, seed: int, x, z: int) -> int {
	n := clamp(fbm_noise_2d(f64(x), f64(z), 4, i64(seed)) * 0.8 + 0.5, 0, 1)
	return clamp(int(base + amp * n), 1, WORLD_HEIGHT - 8) // leave room for boulders
}

// generates a chunk into t right now, on this thread (see chunk_jobs.odin for background generation)
chunk_generate :: proc(t: ^Terrain, coord: [2]int) {
	t.chunks[coord] = chunk_build(t.seed, coord)
}

// builds one chunk from the seed. touches no shared state (only reads tree_templates), so worker
// threads can run it; the same seed and coord always give the same chunk
chunk_build :: proc(seed: int, coord: [2]int) -> ^Chunk {
	assert(tree_templates_ready, "call sim.tree_templates_init() before generating chunks")
	assert(structures_ready, "call sim.structures_init() before generating chunks")

	c := new(Chunk)
	c.seed = seed
	c.coord = coord
	c.origin = {f32(coord.x * CHUNK_SIZE), 0, f32(coord.y * CHUNK_SIZE)}
	c.blocks = voxel_grid_init(CHUNK_SIZE, WORLD_HEIGHT, CHUNK_SIZE)

	ox := coord.x * CHUNK_SIZE
	oz := coord.y * CHUNK_SIZE

	// biome settings for the chunk plus padding, blurred so heights blend across biome borders
	PAD :: BIOME_BLEND_PAD
	N :: CHUNK_SIZE + 2 * PAD
	biomes := make([]BiomeType, N * N, context.temp_allocator)
	base := make([]f32, N * N, context.temp_allocator)
	amp := make([]f32, N * N, context.temp_allocator)
	for j in 0..<N {
		for i in 0..<N {
			k := i + j * N
			biomes[k] = get_biome(ox - PAD + i, oz - PAD + j, seed)
			terrain := biome_terrain(biomes[k])
			base[k] = terrain.base
			amp[k] = terrain.amplitude
		}
	}
	blur_2d(base, N, N, BIOME_BLEND_RADIUS)
	blur_2d(amp, N, N, BIOME_BLEND_RADIUS)

	g := &c.blocks
	for z in 0..<CHUNK_SIZE {
		for x in 0..<CHUNK_SIZE {
			k := (x + PAD) + (z + PAD) * N
			h := column_height(base[k], amp[k], seed, ox + x, oz + z)

			biome := biomes[k]
			for y in 0..<h {
				id := y == h - 1 ? surface_block_for_biome(biome) : subsurface_block_for_biome(biome)
				voxel_grid_set(g, x, y, z, id)
			}
			for y in h..<WATER_LEVEL {
				voxel_grid_set(g, x, y, z, .Water)
			}
		}
	}

	chunk_biome :: proc(biomes: []BiomeType, x, z: int) -> BiomeType {
		return biomes[(x + PAD) + (z + PAD) * N]
	}

	structures_stamp(g, seed, ox, oz)

	state := rand.create(chunk_rng_seed(seed, coord, 1))
	context.random_generator = rand.default_random_generator(&state)

	// boulders stay clear of the chunk edges so they never need to write into a neighbour
	for _ in 0..<BOULDER_ATTEMPTS_PER_CHUNK {
		large := rand.float32() < 0.25
		r := large ? rand.float32_range(2, 3.5) : rand.float32_range(0.7, 1.5)
		margin := int(r * 1.3) + 2
		x := margin + rand.int_max(CHUNK_SIZE - 2 * margin)
		z := margin + rand.int_max(CHUNK_SIZE - 2 * margin)

		biome := chunk_biome(biomes, x, z)
		if rand.float32() >= boulder_chance(biome) do continue
		if structure_any_near(ox + x, oz + z, margin) do continue

		y := voxel_get_floor(g^, x, z)
		if voxel_grid_get(g^, x, y - 1, z) == .Water do continue

		mossy := biome == .Forest || biome == .Swamp
		place_boulder(g, {f32(x) + 0.5, f32(y) + r * 0.2, f32(z) + 0.5}, r, mossy)
	}

	// trees are stamped into the blocks, after boulders so they never grow out of one.
	// like boulders, a whole tree stays inside this chunk, so trees never need to write into a neighbour
	for _ in 0..<TREE_ATTEMPTS_PER_CHUNK {
		x := rand.int_max(CHUNK_SIZE)
		z := rand.int_max(CHUNK_SIZE)
		y := voxel_get_floor(g^, x, z)

		biome := chunk_biome(biomes, x, z)
		if voxel_grid_get(g^, x, y - 1, z) != surface_block_for_biome(biome) do continue // not on water or boulders

		type, ok := tree_type_for_biome(biome)
		if !ok do continue
		variant := rand.int_max(TREE_VARIANTS)

		template := &tree_templates[type][variant]
		if template.width == 0 do continue // a type that's switched off
		hx, hz := template.width / 2, template.depth / 2
		if x < hx || x >= CHUNK_SIZE - hx || z < hz || z >= CHUNK_SIZE - hz do continue // would cross the chunk edge
		if y + template.height > WORLD_HEIGHT do continue
		if structure_any_near(ox + x, oz + z, max(hx, hz) + 1) do continue

		stamp_tree(g, template, x, y, z)
		append(&c.trees, TreeSpawn{
			position = {f32(ox + x) + 0.5, f32(y), f32(oz + z) + 0.5}, // centered on the trunk's block
			type     = type,
			variant  = variant,
		})
	}
	return c
}

// separable box blur, run twice so the result is close to a smooth (tent) falloff
blur_2d :: proc(values: []f32, width, depth, radius: int) {
	tmp := make([]f32, len(values))
	defer delete(tmp)

	for _ in 0..<2 {
		for z in 0..<depth {
			for x in 0..<width {
				sum: f32
				for k in -radius..=radius {
					sum += values[clamp(x + k, 0, width - 1) + z * width]
				}
				tmp[x + z * width] = sum / f32(2 * radius + 1)
			}
		}
		for z in 0..<depth {
			for x in 0..<width {
				sum: f32
				for k in -radius..=radius {
					sum += tmp[x + clamp(z + k, 0, depth - 1) * width]
				}
				values[x + z * width] = sum / f32(2 * radius + 1)
			}
		}
	}
}

// squashed lumpy ellipsoid of stone, partly buried; mossy boulders get a green top
place_boulder :: proc(g: ^VoxelGrid, c: [3]f32, r: f32, mossy: bool) {
	radii := [3]f32{r * rand.float32_range(0.9, 1.3), r * rand.float32_range(0.6, 0.85), r * rand.float32_range(0.9, 1.3)}

	lo := [3]int{int(c.x - radii.x) - 1, int(c.y - radii.y) - 1, int(c.z - radii.z) - 1}
	hi := [3]int{int(c.x + radii.x) + 1, int(c.y + radii.y) + 1, int(c.z + radii.z) + 1}

	for x in lo.x..=hi.x {
		for y in lo.y..=hi.y {
			for z in lo.z..=hi.z {
				d := ([3]f32{f32(x), f32(y), f32(z)} + 0.5 - c) / radii
				dist := linalg.dot(d, d)
				if dist > 1 do continue
				if dist > 0.75 && rand.float32() < 0.25 do continue // chip the surface
				tree_set(g, x, y, z, .Stone, replace = false)
			}
		}
	}

	if !mossy do return
	for x in lo.x..=hi.x {
		for z in lo.z..=hi.z {
			for y := hi.y; y >= lo.y; y -= 1 {
				if voxel_grid_get(g^, x, y, z) != .Stone do continue
				if rand.float32() < 0.75 do tree_set(g, x, y, z, .Mossy_Stone)
				break
			}
		}
	}
}

// frees one chunk's data
chunk_free :: proc(t: ^Terrain, coord: [2]int) {
	c, ok := t.chunks[coord]
	if !ok do return
	chunk_destroy(c)
	delete_key(&t.chunks, coord)
}

chunk_destroy :: proc(c: ^Chunk) {
	delete(c.trees)
	delete(c.blocks.blocks)
	free(c)
}

// generates the chunks around world position p right now, so movement there can be simulated
terrain_ensure_around :: proc(t: ^Terrain, p: [3]f32, radius := 1) {
	center := chunk_coord(int(math.floor(p.x)), int(math.floor(p.z)))
	for dz in -radius..=radius {
		for dx in -radius..=radius {
			coord := center + {dx, dz}
			if chunk_in_world(coord) && coord not_in t.chunks do chunk_generate(t, coord)
		}
	}
}
