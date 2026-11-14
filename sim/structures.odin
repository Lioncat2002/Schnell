package sim

import vox "../engine/loaders"

// buildings made in MagicaVoxel, stamped into the chunk blocks so they collide on client and server.
// a building can cross chunk borders: every chunk it overlaps stamps its own part. that only works
// because a placement (and the ground height under it) is worked out from fixed data and the seed,
// never from other chunks.
//
// colours: each distinct .vox colour becomes a BlockID from VOX_BLOCK_FIRST up; structure_colors
// holds the colour for the game's mesher. the files are embedded with #load, so client and server
// always build the same blocks.

VOX_BLOCK_FIRST :: 64 // BlockIDs from here up are .vox colours (the named blocks stay below)

StructureTemplate :: struct {
	name:   string,
	blocks: VoxelGrid, // y-up, BlockIDs from VOX_BLOCK_FIRST up
}

StructurePlacement :: struct {
	template: int,
	corner:   [2]int, // world x/z of the footprint's corner (after rotation)
	rotation: int, // quarter turns: 0..3
}

// one test building next to the spawn point; villages will fill this from their plan later
STRUCTURE_FILES := [?]struct {
	name: string,
	data: []u8,
}{{"shop1", #load("../client/res/shop1.vox")}}

structure_templates: [dynamic]StructureTemplate
structure_placements: [dynamic]StructurePlacement
structure_colors: [256 - VOX_BLOCK_FIRST][3]f32 // colour of BlockID(VOX_BLOCK_FIRST + i)
structure_color_count: int
structures_ready: bool

// loads every template and the placements. call once at startup, before generating chunks
// (and before chunk worker threads start: they only read these)
structures_init :: proc() {
	if structures_ready do return
	colors := make(map[[3]u8]BlockID, allocator = context.temp_allocator)

	for f in STRUCTURE_FILES {
		v, ok := vox.load_from_data(f.data)
		assert(ok && len(v.models) > 0, "couldn't load structure .vox")
		m := v.models[0]

		// MagicaVoxel is z-up; the game is y-up. game (x, y, z) = vox (x, z, size.y-1-y), same as vox_model.odin
		g := voxel_grid_init(m.size.x, m.size.z, m.size.y)
		for vx in m.voxels {
			c := v.palette[vx.color_index]
			rgb := [3]u8{c.r, c.g, c.b}
			id, found := colors[rgb]
			if !found {
				assert(
					structure_color_count < len(structure_colors),
					"too many distinct structure colours",
				)
				id = BlockID(VOX_BLOCK_FIRST + structure_color_count)
				structure_colors[structure_color_count] = {f32(c.r), f32(c.g), f32(c.b)} / 255
				structure_color_count += 1
				colors[rgb] = id
			}
			voxel_grid_set(&g, int(vx.pos.x), int(vx.pos.z), m.size.y - 1 - int(vx.pos.y), id)
		}
		for model in v.models do delete(model.voxels)
		delete(v.models)

		append(&structure_templates, StructureTemplate{name = f.name, blocks = g})
	}

	// test placement: shop1 a few blocks from the spawn point (0.5, 0.5), so players don't spawn inside it
	append(&structure_placements, StructurePlacement{template = 0, corner = {4, 4}, rotation = 0})
	structures_ready = true
}

// width and depth of the placed footprint (rotation swaps them)
structure_footprint :: proc(p: StructurePlacement) -> [2]int {
	g := structure_templates[p.template].blocks
	return p.rotation % 2 == 0 ? {g.width, g.depth} : {g.depth, g.width}
}

// is world column x, z within margin blocks of the placement's footprint?
structure_near :: proc(p: StructurePlacement, x, z, margin: int) -> bool {
	size := structure_footprint(p)
	return(
		x >= p.corner.x - margin &&
		x < p.corner.x + size.x + margin &&
		z >= p.corner.y - margin &&
		z < p.corner.y + size.y + margin \
	)
}

// is world column x, z close to any structure? (keeps trees and boulders out of buildings)
structure_any_near :: proc(x, z, margin: int) -> bool {
	for p in structure_placements {
		if structure_near(p, x, z, margin) do return true
	}
	return false
}

// template coordinates for footprint column (fx, fz) of a rotated placement
@(private)
structure_template_xz :: proc(p: StructurePlacement, fx, fz: int) -> (tx, tz: int) {
	g := structure_templates[p.template].blocks
	switch p.rotation & 3 {
	case 1:
		return fz, g.depth - 1 - fx
	case 2:
		return g.width - 1 - fx, g.depth - 1 - fz
	case 3:
		return g.width - 1 - fz, fx
	}
	return fx, fz
}

// stamps the part of every placement that falls inside this chunk (g, with its corner at world ox, oz).
// the building's floor sits on the ground at its footprint centre (terrain_height_at, from the seed, so
// every chunk agrees); its box is cleared first so hills don't fill the rooms, and a stone foundation
// fills the gap under the floor on low ground
structures_stamp :: proc(g: ^VoxelGrid, seed: int, ox, oz: int) {
	for p in structure_placements {
		size := structure_footprint(p)
		// skip placements that don't touch this chunk
		outside_x := p.corner.x + size.x <= ox || p.corner.x >= ox + CHUNK_SIZE
		outside_z := p.corner.y + size.y <= oz || p.corner.y >= oz + CHUNK_SIZE
		if outside_x || outside_z do continue

		t := &structure_templates[p.template].blocks
		floor_y := terrain_height_at(seed, p.corner.x + size.x / 2, p.corner.y + size.y / 2)
		if floor_y + t.height > WORLD_HEIGHT do continue

		for fz in 0 ..< size.y {
			for fx in 0 ..< size.x {
				lx := p.corner.x + fx - ox
				lz := p.corner.y + fz - oz
				if lx < 0 || lx >= CHUNK_SIZE || lz < 0 || lz >= CHUNK_SIZE do continue

				tx, tz := structure_template_xz(p, fx, fz)
				for ty in 0 ..< t.height {
					voxel_grid_set(g, lx, floor_y + ty, lz, voxel_grid_get(t^, tx, ty, tz))
				}

				// foundation under columns that have a floor block
				if (voxel_grid_get(t^, tx, 0, tz) == .Air || voxel_grid_get(t^, tx, 0, tz) == .Air) do continue
				for y := floor_y - 1; y >= 0; y -= 1 {
					b := voxel_grid_get(g^, lx, y, lz)
					if b != .Air && b != .Water do break
					current_biome := get_biome(ox + lx, oz + lz, seed)
					fill_block := surface_block_for_biome(current_biome)
					voxel_grid_set(g, lx, y, lz, fill_block)
				}
			}
		}
	}
}
