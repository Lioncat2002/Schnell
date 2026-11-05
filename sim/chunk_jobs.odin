package sim

import "core:os"
import "core:sync"
import "core:thread"

// background chunk generation. the main thread asks for chunks with chunk_jobs_request; worker threads
// run chunk_build; chunk_jobs_collect (main thread) moves finished chunks into the Terrain.
// the Terrain itself is only ever touched by the main thread, so nothing else needs locking.
// movement that needs a chunk *now* still uses chunk_generate / terrain_ensure_around; a background
// copy of the same chunk arriving later is simply dropped.

ChunkRequest :: struct {
	coord: [2]int,
	seed:  int,
}

ChunkJobs :: struct {
	mutex:     sync.Mutex,
	cond:      sync.Cond,
	requests:  [dynamic]ChunkRequest, // waiting for a worker (guarded by mutex)
	results:   [dynamic]^Chunk,       // built, waiting for chunk_jobs_collect (guarded by mutex)
	quit:      bool,                  // guarded by mutex
	threads:   [dynamic]^thread.Thread,
	in_flight: map[[2]int]int,        // main thread only: requested and not collected yet -> seed
}

// starts the worker threads; workers = 0 uses all cores but one
chunk_jobs_start :: proc(j: ^ChunkJobs, workers := 0) {
	n := workers > 0 ? workers : max(1, os.get_processor_core_count() - 1)
	for _ in 0..<n {
		// no init context: each thread gets its own default context, so its own temp allocator
		append(&j.threads, thread.create_and_start_with_poly_data(j, chunk_worker))
	}
}

chunk_jobs_stop :: proc(j: ^ChunkJobs) {
	sync.mutex_lock(&j.mutex)
	j.quit = true
	sync.mutex_unlock(&j.mutex)
	sync.cond_broadcast(&j.cond)

	for t in j.threads {
		thread.join(t)
		thread.destroy(t)
	}
	clear(&j.threads)
	for c in j.results do chunk_destroy(c)
	clear(&j.results)
	clear(&j.requests)
	clear(&j.in_flight)
}

// asks a worker to build the chunk at coord, unless it exists, is already coming, or is outside the world
chunk_jobs_request :: proc(j: ^ChunkJobs, t: ^Terrain, coord: [2]int) -> bool {
	if !chunk_in_world(coord) || coord in t.chunks || coord in j.in_flight do return false
	j.in_flight[coord] = t.seed

	sync.mutex_lock(&j.mutex)
	append(&j.requests, ChunkRequest{coord, t.seed})
	sync.mutex_unlock(&j.mutex)
	sync.cond_signal(&j.cond)
	return true
}

// chunks requested and not collected yet
chunk_jobs_pending :: proc(j: ^ChunkJobs) -> int {
	return len(j.in_flight)
}

// moves finished chunks into t. chunks for an old seed, or ones generated synchronously meanwhile, are dropped
chunk_jobs_collect :: proc(j: ^ChunkJobs, t: ^Terrain) {
	done := make([dynamic]^Chunk, context.temp_allocator)
	sync.mutex_lock(&j.mutex)
	append(&done, ..j.results[:])
	clear(&j.results)
	sync.mutex_unlock(&j.mutex)

	for c in done {
		if seed, ok := j.in_flight[c.coord]; ok && seed == c.seed do delete_key(&j.in_flight, c.coord)
		if c.seed != t.seed || c.coord in t.chunks {
			chunk_destroy(c)
			continue
		}
		t.chunks[c.coord] = c
	}
}

// forgets every request (used when the seed changes); chunks still being built are dropped when collected
chunk_jobs_cancel :: proc(j: ^ChunkJobs) {
	sync.mutex_lock(&j.mutex)
	clear(&j.requests)
	sync.mutex_unlock(&j.mutex)
	clear(&j.in_flight)
}

@(private)
chunk_worker :: proc(j: ^ChunkJobs) {
	for {
		sync.mutex_lock(&j.mutex)
		for len(j.requests) == 0 && !j.quit do sync.cond_wait(&j.cond, &j.mutex)
		if j.quit {
			sync.mutex_unlock(&j.mutex)
			return
		}
		req := pop_front(&j.requests)
		sync.mutex_unlock(&j.mutex)

		c := chunk_build(req.seed, req.coord)
		free_all(context.temp_allocator) // this thread's own temp allocator

		sync.mutex_lock(&j.mutex)
		append(&j.results, c)
		sync.mutex_unlock(&j.mutex)
	}
}
