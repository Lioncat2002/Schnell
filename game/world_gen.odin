package game

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:time"
import "../src"

WORLD_SIZE   :: 768 // blocks along x and z
WORLD_HEIGHT :: 48
WATER_LEVEL  :: 8   // columns lower than this fill with water
CHUNK_SIZE   :: 32  // blocks along x and z per chunk; chunks span the full height
CHUNK_BUILD_BUDGET_MS :: 4 // time per frame spent meshing chunks

BIOME_BLEND_RADIUS :: 12 // how many blocks the height change between two biomes is spread over

BOULDER_ATTEMPTS :: 1500

// how a biome shapes the ground: height = base + amplitude * noise(0..1)
BiomeTerrain :: struct {
	base:      f32,
	amplitude: f32,
}

biome_terrain :: proc(biome: BiomeType) -> BiomeTerrain {
	switch biome {
	case .Plains: return {8.5, 3}  // mostly flat
	case .Desert: return {8.5, 3}  // mostly flat, gentle dunes
	case .Forest: return {8.5, 9}  // rolling hills
	case .Tundra: return {9, 28}   // mountains
	case .Swamp:  return {3.5, 4}  // mostly below WATER_LEVEL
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
	}
	return 0
}

Chunk :: struct {
	origin: [3]f32, // world position of the chunk's corner
	model:  src.Model,
}

world_generate :: proc(width, depth, height: int, seed: int) -> VoxelGrid {
	g := voxel_grid_init(width, height, depth)

	biomes := make([]BiomeType, width * depth)
	defer delete(biomes)
	base := make([]f32, width * depth)
	defer delete(base)
	amp := make([]f32, width * depth)
	defer delete(amp)

	for z in 0..<depth {
		for x in 0..<width {
			i := x + z * width
			biomes[i] = get_biome(x, z, seed)
			t := biome_terrain(biomes[i])
			base[i] = t.base
			amp[i] = t.amplitude
		}
	}

	// blur the per-biome height settings so biome borders become slopes instead of cliffs
	blur_2d(base, width, depth, BIOME_BLEND_RADIUS)
	blur_2d(amp, width, depth, BIOME_BLEND_RADIUS)

	for z in 0..<depth {
		for x in 0..<width {
			i := x + z * width
			n := clamp(fbm_noise_2d(f64(x), f64(z), 4, i64(seed)) * 0.8 + 0.5, 0, 1)
			h := clamp(int(base[i] + amp[i] * n), 1, height - 8) // leave room for boulders

			biome := biomes[i]
			for y in 0..<h {
				id := y == h - 1 ? surface_block_for_biome(biome) : subsurface_block_for_biome(biome)
				voxel_grid_set(&g, x, y, z, id)
			}
			for y in h..<WATER_LEVEL {
				voxel_grid_set(&g, x, y, z, .Water)
			}
		}
	}

	place_boulders(&g, seed)
	return g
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

// --- boulders ---

place_boulders :: proc(g: ^VoxelGrid, seed: int) {
	state := rand.create(u64(seed) + 7919)
	context.random_generator = rand.default_random_generator(&state)

	for _ in 0..<BOULDER_ATTEMPTS {
		x := rand.int_max(g.width)
		z := rand.int_max(g.depth)
		biome := get_biome(x, z, seed)
		if rand.float32() >= boulder_chance(biome) do continue

		y := voxel_get_floor(g^, x, z)
		if voxel_grid_get(g^, x, y - 1, z) == .Water do continue

		r := rand.float32() < 0.25 ? rand.float32_range(2, 3.5) : rand.float32_range(0.7, 1.5)
		mossy := biome == .Forest || biome == .Swamp
		place_boulder(g, {f32(x) + 0.5, f32(y) + r * 0.2, f32(z) + 0.5}, r, mossy)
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

// --- chunks ---

// queues every chunk of the current grid for meshing; chunks_update does the work over the next frames
chunks_build :: proc(app: ^App) {
	chunks_destroy(app)
	g := app.grid

	count_x := (g.width + CHUNK_SIZE - 1) / CHUNK_SIZE
	count_z := (g.depth + CHUNK_SIZE - 1) / CHUNK_SIZE
	resize(&app.chunk_ready, count_x * count_z)

	for cz in 0..<count_z {
		for cx in 0..<count_x {
			append(&app.chunk_queue, [2]int{cx, cz})
		}
	}
}

// meshes queued chunks, nearest to the player first, until this frame's time budget runs out
chunks_update :: proc(app: ^App) {
	start := time.tick_now()
	p := app.player.position

	for len(app.chunk_queue) > 0 {
		nearest := 0
		nearest_dist := max(f32)
		for c, i in app.chunk_queue {
			center := ([2]f32{f32(c.x), f32(c.y)} + 0.5) * CHUNK_SIZE
			d := (center.x - p.x) * (center.x - p.x) + (center.y - p.z) * (center.y - p.z)
			if d < nearest_dist {
				nearest = i
				nearest_dist = d
			}
		}
		c := app.chunk_queue[nearest]
		unordered_remove(&app.chunk_queue, nearest)
		chunk_mesh(app, c.x, c.y)

		if time.duration_milliseconds(time.tick_since(start)) > CHUNK_BUILD_BUDGET_MS do break
	}
}

chunk_mesh :: proc(app: ^App, chunk_x, chunk_z: int) {
	g := app.grid
	app.chunk_ready[chunk_index(g, chunk_x, chunk_z)] = true

	cx := chunk_x * CHUNK_SIZE
	cz := chunk_z * CHUNK_SIZE
	size_x := min(CHUNK_SIZE, g.width - cx)
	size_z := min(CHUNK_SIZE, g.depth - cz)

	// only sweep up to the tallest block in the chunk; everything above is air
	top := 0
	for z in cz..<cz + size_z {
		for x in cx..<cx + size_x {
			top = max(top, voxel_get_floor(g, x, z))
		}
	}
	if top == 0 do return

	mesh := greedy_mesh_region(g, {cx, 0, cz}, {size_x, top, size_z})
	defer delete(mesh.vertices)
	defer delete(mesh.indices)
	if len(mesh.indices) == 0 do return

	append(&app.chunks, Chunk{
		origin = {f32(cx), 0, f32(cz)},
		model  = src.model_init(mesh.vertices, mesh.indices),
	})
}

chunks_destroy :: proc(app: ^App) {
	for &c in app.chunks {
		src.model_destroy(&c.model)
	}
	clear(&app.chunks)
	clear(&app.chunk_queue)
	clear(&app.chunk_ready)
}

chunk_index :: proc(g: VoxelGrid, chunk_x, chunk_z: int) -> int {
	return chunk_x + chunk_z * ((g.width + CHUNK_SIZE - 1) / CHUNK_SIZE)
}

// whether the ground under world position p has been meshed yet
chunk_ready_at :: proc(app: ^App, p: [3]f32) -> bool {
	x := int(p.x) / CHUNK_SIZE
	z := int(p.z) / CHUNK_SIZE
	i := chunk_index(app.grid, x, z)
	return p.x >= 0 && p.z >= 0 && i < len(app.chunk_ready) && app.chunk_ready[i]
}

// horizontal distance from p to the nearest point of the chunk's footprint
chunk_distance :: proc(c: Chunk, p: [3]f32) -> f32 {
	dx := max(c.origin.x - p.x, 0, p.x - (c.origin.x + CHUNK_SIZE))
	dz := max(c.origin.z - p.z, 0, p.z - (c.origin.z + CHUNK_SIZE))
	return math.sqrt(dx * dx + dz * dz)
}
