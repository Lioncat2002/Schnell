package client

import vox "../engine/loaders"

// turns the first model of a MagicaVoxel file into a mesh at voxel_size world units per voxel.
// the base of the model sits at y=0, centered on the middle of its bottom layer (the trunk for a tree),
// so it can be placed at a block center like the generated trees
vox_mesh_from_data :: proc(data: []u8, voxel_size: f32) -> (MeshData, bool) {
	v, ok := vox.load_from_data(data)
	if !ok || len(v.models) == 0 do return {}, false
	defer {
		for m in v.models do delete(m.voxels)
		delete(v.models)
	}
	m := v.models[0]

	// MagicaVoxel is z-up; the game is y-up. game (x, y, z) = vox (x, z, size.y-1-y),
	// which rotates the model instead of mirroring it
	grid := voxel_grid_init(m.size.x, m.size.z, m.size.y)
	defer delete(grid.blocks)
	for vx in m.voxels {
		p := [3]int{int(vx.pos.x), int(vx.pos.z), m.size.y - 1 - int(vx.pos.y)}
		voxel_grid_set(&grid, p.x, p.y, p.z, BlockID(vx.color_index)) // palette index, not a real BlockID
	}

	palette: VoxPalette
	for c, i in v.palette {
		palette[i] = {f32(c.r), f32(c.g), f32(c.b)} / 255
	}

	// center: middle of the voxels in the lowest occupied layer
	base_y := grid.height
	for vx in m.voxels do base_y = min(base_y, int(vx.pos.z))
	sum: [2]f32
	count: f32
	for vx in m.voxels {
		if int(vx.pos.z) != base_y do continue
		sum += {f32(vx.pos.x), f32(m.size.y - 1 - int(vx.pos.y))} + 0.5
		count += 1
	}
	center := sum / count

	mesh := greedy_mesh_volume(grid, &palette)
	for i := 0; i < len(mesh.vertices); i += 9 {
		mesh.vertices[i+0] = (mesh.vertices[i+0] - center.x) * voxel_size
		mesh.vertices[i+1] = (mesh.vertices[i+1] - f32(base_y)) * voxel_size
		mesh.vertices[i+2] = (mesh.vertices[i+2] - center.y) * voxel_size
	}
	return mesh, true
}
