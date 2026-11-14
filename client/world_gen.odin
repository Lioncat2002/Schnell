package client

import "core:math"
import "core:slice"
import "core:time"
import "../engine"
import ecs "../odecs/src"
import "../engine/components"
import "game_components"
import "../sim"

// the world is infinite and streamed in chunks around the player. the chunk data (blocks, with trees
// and boulders stamped in) lives in sim.Terrain and is generated on worker threads (app.chunk_jobs);
// this side meshes a chunk once all 8 neighbours exist (the mesher and AO read one block past the edge)
// and frees it when far away.

CHUNK_BUILD_BUDGET_MS :: 4  // time per frame spent meshing chunks (generation happens on worker threads)
CHUNK_UNLOAD_MARGIN   :: 2  // chunks beyond the load radius + this are freed (avoids load/unload thrash)
MAX_CHUNKS_IN_FLIGHT  :: 32 // chunk requests queued for the workers at once; kept small so the nearest go first

// the game's GPU side of a chunk
ChunkRender :: struct {
	model:  engine.Model,    // zero when the chunk has no faces
	entity: ecs.EntityID, // the chunk's mesh entity (Position, Model, TerrainChunk); only exists when model does
}

ChunkStreaming :: struct {
	render:      map[[2]int]^ChunkRender, // meshed chunks
	load_order:  [dynamic][2]int,         // chunk offsets within the load radius, nearest first
	load_radius: int,
}

// --- streaming ---

terrain_update :: proc(app: ^App) {
	t := &app.terrain
	st := &app.streaming
	player_pos := player_position(app)
	center := sim.chunk_coord(int(math.floor(player_pos.x)), int(math.floor(player_pos.z)))
	streaming_set_load_radius(st, int(app.render_distance / sim.CHUNK_SIZE) + 1)

	jobs := &app.chunk_jobs
	sim.chunk_jobs_collect(jobs, t)

	// nearest chunk first: ask the workers for it and its neighbours; once they're all here, mesh it.
	// meshing (main thread, GPU upload) stops when over budget
	start := time.tick_now()
	meshing := true
	for offset in st.load_order {
		coord := center + offset
		if !sim.chunk_in_world(coord) || coord in st.render do continue

		ready := true
		for dz in -1..=1 {
			for dx in -1..=1 {
				n := coord + {dx, dz}
				if n in t.chunks || !sim.chunk_in_world(n) do continue // outside the world reads as air
				ready = false
				if sim.chunk_jobs_pending(jobs) < MAX_CHUNKS_IN_FLIGHT do sim.chunk_jobs_request(jobs, t, n)
			}
		}
		if ready && meshing {
			chunk_mesh(app, coord)
			meshing = time.duration_milliseconds(time.tick_since(start)) <= CHUNK_BUILD_BUDGET_MS
		}
		if !meshing && sim.chunk_jobs_pending(jobs) >= MAX_CHUNKS_IN_FLIGHT do break
	}

	// free chunks that are far away (including ones only generated for movement)
	far := make([dynamic][2]int, context.temp_allocator)
	for coord in t.chunks {
		d := coord - center
		if max(abs(d.x), abs(d.y)) > st.load_radius + CHUNK_UNLOAD_MARGIN do append(&far, coord)
	}
	for coord in far {
		chunk_unload(app, coord)
	}
}

streaming_set_load_radius :: proc(st: ^ChunkStreaming, radius: int) {
	if radius == st.load_radius && len(st.load_order) > 0 do return
	st.load_radius = radius

	clear(&st.load_order)
	for dz in -radius..=radius {
		for dx in -radius..=radius {
			if dx * dx + dz * dz <= radius * radius do append(&st.load_order, [2]int{dx, dz})
		}
	}
	slice.sort_by(st.load_order[:], proc(a, b: [2]int) -> bool {
		return a.x * a.x + a.y * a.y < b.x * b.x + b.y * b.y
	})
}

// frees every chunk; the next terrain_update streams the world back in (used when the seed changes)
terrain_reset :: proc(app: ^App, seed: int) {
	sim.chunk_jobs_cancel(&app.chunk_jobs) // chunks still being built for the old seed are dropped
	coords := make([dynamic][2]int, context.temp_allocator)
	for coord in app.terrain.chunks do append(&coords, coord)
	for coord in coords do chunk_unload(app, coord)
	app.terrain.seed = seed
}

// frees a chunk's data and, if it was meshed, its mesh and entity
chunk_unload :: proc(app: ^App, coord: [2]int) {
	if r, ok := app.streaming.render[coord]; ok {
		if r.model.VAO != 0 {
			ecs.remove_entity(app.world, r.entity) // by id, so only this chunk's entity goes
			engine.model_destroy(&r.model)
		}
		free(r)
		delete_key(&app.streaming.render, coord)
	}
	sim.chunk_free(&app.terrain, coord)
}

// --- meshing ---

// needs all 8 neighbours generated: copies the chunk plus a 1 block border into a padded grid
// so faces and AO along the edges see the neighbouring blocks
chunk_mesh :: proc(app: ^App, coord: [2]int) {
	t := &app.terrain
	c := t.chunks[coord]
	r := new(ChunkRender)
	app.streaming.render[coord] = r

	top := 0
	for z in 0..<sim.CHUNK_SIZE {
		for x in 0..<sim.CHUNK_SIZE {
			top = max(top, voxel_get_floor(c.blocks, x, z))
		}
	}

	if top > 0 {
		padded := VoxelGrid{width = sim.CHUNK_SIZE + 2, height = sim.WORLD_HEIGHT, depth = sim.CHUNK_SIZE + 2}
		padded.blocks = make([]BlockID, padded.width * padded.height * padded.depth, context.temp_allocator)
		ox := coord.x * sim.CHUNK_SIZE
		oz := coord.y * sim.CHUNK_SIZE
		for z in 0..<padded.depth {
			for x in 0..<padded.width {
				src_chunk, lx, lz, ok := sim.terrain_column(t, ox + x - 1, oz + z - 1)
				if !ok do continue
				for y in 0..<sim.WORLD_HEIGHT {
					voxel_grid_set(&padded, x, y, z, voxel_grid_get(src_chunk.blocks, lx, y, lz))
				}
			}
		}

		// only sweep up to the tallest block in the chunk; everything above is air
		mesh := greedy_mesh_region(padded, {1, 0, 1}, {sim.CHUNK_SIZE, top, sim.CHUNK_SIZE})
		defer delete(mesh.vertices)
		defer delete(mesh.indices)
		if len(mesh.indices) > 0 {
			r.model = engine.model_init(mesh.vertices, mesh.indices)
			r.entity = ecs.add_entity(app.world,
				components.Position{c.origin.x, c.origin.y, c.origin.z},
				components.Model{r.model},
				game_components.TerrainChunk{coord},
			)
		}
	}
}

// horizontal distance from p to the nearest point of the footprint of the chunk at origin
chunk_distance :: proc(origin: [3]f32, p: [3]f32) -> f32 {
	dx := max(origin.x - p.x, 0, p.x - (origin.x + sim.CHUNK_SIZE))
	dz := max(origin.z - p.z, 0, p.z - (origin.z + sim.CHUNK_SIZE))
	return math.sqrt(dx * dx + dz * dz)
}
