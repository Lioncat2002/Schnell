package client

import "../sim"

// shorter names for the shared sim types the meshing and tree code uses everywhere
BlockID          :: sim.BlockID
VoxelGrid        :: sim.VoxelGrid
BiomeType        :: sim.BiomeType
Terrain          :: sim.Terrain
voxel_grid_init  :: sim.voxel_grid_init
voxel_grid_get   :: sim.voxel_grid_get
voxel_grid_set   :: sim.voxel_grid_set
voxel_get_floor  :: sim.voxel_get_floor
voxel_get_ground :: sim.voxel_get_ground
tree_set         :: sim.tree_set
tree_ball        :: sim.tree_ball
tree_line        :: sim.tree_line
tree_blob        :: sim.tree_blob
