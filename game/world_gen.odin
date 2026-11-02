package game

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:slice"
import "core:time"
import "../src"
import ecs "../odecs/src"
import "../src/components"
import "game_components"

// the world is infinite and streamed in chunks around the player.
// a chunk is generated (blocks, boulders, tree spots) when the player gets near, meshed once all
// 8 neighbours are generated (the mesher and AO read one block past the edge), and freed when far away.

WORLD_HEIGHT :: 255
WATER_LEVEL  :: 8   // columns lower than this fill with water
CHUNK_SIZE   :: 32  // blocks along x and z per chunk; chunks span the full height
CHUNK_BUILD_BUDGET_MS :: 4 // time per frame spent generating and meshing chunks
CHUNK_UNLOAD_MARGIN   :: 2 // chunks beyond the load radius + this are freed (avoids load/unload thrash)
WORLD_CHUNKS :: 5000
BIOME_BLEND_RADIUS :: 24 // how many blocks the height change between two biomes is spread over
// blur_2d runs twice, so a column's blended height depends on biomes up to 2*radius away.
// generating with this much padding gives every chunk the exact same values along shared borders
BIOME_BLEND_PAD :: 2 * BIOME_BLEND_RADIUS

BOULDER_ATTEMPTS_PER_CHUNK :: 3
TREE_ATTEMPTS_PER_CHUNK    :: 10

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

TreeSpawn :: struct {
	position: [3]f32, // world space
	type:     TreeType,
	variant:  int,
}

Chunk :: struct {
	coord:     [2]int,
	origin:    [3]f32,    // world position of the chunk's corner
	blocks:    VoxelGrid, // CHUNK_SIZE x WORLD_HEIGHT x CHUNK_SIZE, local coordinates
	trees:     [dynamic]TreeSpawn,
	meshed:    bool,
	model:     src.Model, // zero when the chunk has no faces
	entity:    ecs.EntityID, // the chunk's mesh entity (Position, Model, TerrainChunk); only exists when model does
	entities:  [dynamic]ecs.EntityID, // tree entities, spawned once the chunk is meshed
}

Terrain :: struct {
	seed:        int,
	chunks:      map[[2]int]^Chunk,
	load_order:  [dynamic][2]int, // chunk offsets within the load radius, nearest first
	load_radius: int,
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

// --- streaming ---

terrain_update :: proc(app: ^App) {
	t := &app.terrain
	player_pos := player_position(app)
	center := chunk_coord(int(math.floor(player_pos.x)), int(math.floor(player_pos.z)))
	terrain_set_load_radius(t, int(app.render_distance / CHUNK_SIZE) + 1)

	// nearest chunk first: generate it and its neighbours, then mesh it. stop when over budget
	start := time.tick_now()
	over_budget :: proc(start: time.Tick) -> bool {
		return time.duration_milliseconds(time.tick_since(start)) > CHUNK_BUILD_BUDGET_MS
	}

	work: for offset in t.load_order {
		coord := center + offset
		if !chunk_in_world(coord) do continue

		if c, ok := t.chunks[coord]; ok && c.meshed do continue

		for dz in -1..=1 {
			for dx in -1..=1 {
				n := coord + {dx, dz}
				if n in t.chunks || !chunk_in_world(n) do continue
				chunk_generate(t, n)
				if over_budget(start) do break work
			}
		}
		chunk_mesh(app, t.chunks[coord])
		if over_budget(start) do break
	}

	// free chunks that are far away
	far := make([dynamic][2]int, context.temp_allocator)
	for coord in t.chunks {
		d := coord - center
		if max(abs(d.x), abs(d.y)) > t.load_radius + CHUNK_UNLOAD_MARGIN do append(&far, coord)
	}
	for coord in far {
		chunk_unload(app, coord)
	}
}

terrain_set_load_radius :: proc(t: ^Terrain, radius: int) {
	if radius == t.load_radius && len(t.load_order) > 0 do return
	t.load_radius = radius

	clear(&t.load_order)
	for dz in -radius..=radius {
		for dx in -radius..=radius {
			if dx * dx + dz * dz <= radius * radius do append(&t.load_order, [2]int{dx, dz})
		}
	}
	slice.sort_by(t.load_order[:], proc(a, b: [2]int) -> bool {
		return a.x * a.x + a.y * a.y < b.x * b.x + b.y * b.y
	})
}

// frees every chunk; the next terrain_update streams the world back in (used when the seed changes)
terrain_reset :: proc(app: ^App, seed: int) {
	coords := make([dynamic][2]int, context.temp_allocator)
	for coord in app.terrain.chunks do append(&coords, coord)
	for coord in coords do chunk_unload(app, coord)
	app.terrain.seed = seed
}

chunk_unload :: proc(app: ^App, coord: [2]int) {
	c, ok := app.terrain.chunks[coord]
	if !ok do return

	// removed by id, so only this chunk's own entities go
	for e in c.entities do ecs.remove_entity(app.world, e)
	if c.model.VAO != 0 {
		ecs.remove_entity(app.world, c.entity)
		src.model_destroy(&c.model)
	}
	delete(c.entities)
	delete(c.trees)
	delete(c.blocks.blocks)
	free(c)
	delete_key(&app.terrain.chunks, coord)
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

chunk_generate :: proc(t: ^Terrain, coord: [2]int) {
	c := new(Chunk)
	c.coord = coord
	c.origin = {f32(coord.x * CHUNK_SIZE), 0, f32(coord.y * CHUNK_SIZE)}
	c.blocks = voxel_grid_init(CHUNK_SIZE, WORLD_HEIGHT, CHUNK_SIZE)
	t.chunks[coord] = c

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
			biomes[k] = get_biome(ox - PAD + i, oz - PAD + j, t.seed)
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
			n := clamp(fbm_noise_2d(f64(ox + x), f64(oz + z), 4, i64(t.seed)) * 0.8 + 0.5, 0, 1)
			h := clamp(int(base[k] + amp[k] * n), 1, WORLD_HEIGHT - 8) // leave room for boulders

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

	state := rand.create(chunk_rng_seed(t.seed, coord, 1))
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

		y := voxel_get_floor(g^, x, z)
		if voxel_grid_get(g^, x, y - 1, z) == .Water do continue

		mossy := biome == .Forest || biome == .Swamp
		place_boulder(g, {f32(x) + 0.5, f32(y) + r * 0.2, f32(z) + 0.5}, r, mossy)
	}

	// tree spots; the entities are created when the chunk is meshed
	for _ in 0..<TREE_ATTEMPTS_PER_CHUNK {
		x := rand.int_max(CHUNK_SIZE)
		z := rand.int_max(CHUNK_SIZE)
		y := voxel_get_floor(g^, x, z)

		biome := chunk_biome(biomes, x, z)
		if voxel_grid_get(g^, x, y - 1, z) != surface_block_for_biome(biome) do continue // not on water or boulders

		type, ok := tree_type_for_biome(biome)
		if !ok do continue

		append(&c.trees, TreeSpawn{
			position = {f32(ox + x) + 0.5, f32(y), f32(oz + z) + 0.5}, // centered on the block
			type     = type,
			variant  = rand.int_max(TREE_VARIANTS),
		})
	}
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

// --- meshing ---

// needs all 8 neighbours generated: copies the chunk plus a 1 block border into a padded grid
// so faces and AO along the edges see the neighbouring blocks
chunk_mesh :: proc(app: ^App, c: ^Chunk) {
	t := &app.terrain
	c.meshed = true

	top := 0
	for z in 0..<CHUNK_SIZE {
		for x in 0..<CHUNK_SIZE {
			top = max(top, voxel_get_floor(c.blocks, x, z))
		}
	}

	if top > 0 {
		padded := VoxelGrid{width = CHUNK_SIZE + 2, height = WORLD_HEIGHT, depth = CHUNK_SIZE + 2}
		padded.blocks = make([]BlockID, padded.width * padded.height * padded.depth, context.temp_allocator)
		ox := c.coord.x * CHUNK_SIZE
		oz := c.coord.y * CHUNK_SIZE
		for z in 0..<padded.depth {
			for x in 0..<padded.width {
				src_chunk, lx, lz, ok := terrain_column(t, ox + x - 1, oz + z - 1)
				if !ok do continue
				for y in 0..<WORLD_HEIGHT {
					voxel_grid_set(&padded, x, y, z, voxel_grid_get(src_chunk.blocks, lx, y, lz))
				}
			}
		}

		// only sweep up to the tallest block in the chunk; everything above is air
		mesh := greedy_mesh_region(padded, {1, 0, 1}, {CHUNK_SIZE, top, CHUNK_SIZE})
		defer delete(mesh.vertices)
		defer delete(mesh.indices)
		if len(mesh.indices) > 0 {
			c.model = src.model_init(mesh.vertices, mesh.indices)
			c.entity = ecs.add_entity(app.world,
				components.Position{c.origin.x, c.origin.y, c.origin.z},
				components.Model{c.model},
				game_components.TerrainChunk{c.coord},
			)
		}
	}

	// trees share the pre-generated models from tree_models_init
	for tree in c.trees {
		p := tree.position
		model := components.Model{tree_models[tree.type][tree.variant]}
		e := ecs.add_entity(app.world, components.Position{p.x, p.y, p.z}, model, game_components.Tree{tree.type, tree.variant})
		append(&c.entities, e)
	}
}

// horizontal distance from p to the nearest point of the footprint of the chunk at origin
chunk_distance :: proc(origin: [3]f32, p: [3]f32) -> f32 {
	dx := max(origin.x - p.x, 0, p.x - (origin.x + CHUNK_SIZE))
	dz := max(origin.z - p.z, 0, p.z - (origin.z + CHUNK_SIZE))
	return math.sqrt(dx * dx + dz * dz)
}
