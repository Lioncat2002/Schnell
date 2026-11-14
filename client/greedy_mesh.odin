package client

import "../sim"

MeshData :: struct {
    vertices: [dynamic]f32, // pos(3) normal(3) color(3)
    indices:  [dynamic]u32,
}

// one face in the sweep mask; quads only merge when block AND ambient occlusion match
MaskCell :: struct {
    block: BlockID,
    ao:    [4]u8, // 0 (fully occluded) .. 3 (open), one per quad corner
}

// brightness for each AO level, baked into the vertex color
AO_CURVE :: [4]f32{0.7, 0.7, 0.85, 1.0}

block_color :: proc(id: BlockID) -> [3]f32 {
    // colours from stamped .vox structures
    if u8(id) >= sim.VOX_BLOCK_FIRST do return sim.structure_colors[u8(id) - sim.VOX_BLOCK_FIRST]

    switch id {
    case .Grass: return {0.463, 0.722, 0.275}
    case .Dirt:  return {0.45, 0.28, 0.13}
    case .Sand:  return {0.9, 0.8, 0.6}
    case .Stone: return {0.5, 0.5, 0.5}
    case .Water: return {0.2, 0.4, 0.8}
    case .Air:   return {0,0,0}
    case .Snow:  return {1,1,1}
    case .Mossy_Stone:   return {0.38, 0.50, 0.30}
    case .Wood:          return {0.40, 0.26, 0.13}
    case .Birch_Wood:    return {0.90, 0.88, 0.82}
    case .Birch_Bark:    return {0.18, 0.16, 0.14}
    case .Leaves:        return {0.30, 0.62, 0.20}
    case .Leaves_Dark:   return {0.20, 0.48, 0.15}
    case .Birch_Leaves:  return {0.60, 0.75, 0.25}
    case .Pine_Leaves:   return {0.12, 0.36, 0.20}
    case .Willow_Leaves: return {0.45, 0.62, 0.30}
    case .Cactus:        return {0.25, 0.55, 0.25}
    }
    return {1,0,1}
}

is_solid :: proc(id: BlockID) -> bool { return id != .Air }

// water is see-through-ish, so it shouldn't darken what's next to it
is_occluder :: proc(id: BlockID) -> bool { return id != .Air && id != .Water }

// palette: when set, the grid holds palette indices (e.g. from a .vox model) instead of BlockIDs;
// 0 is still empty, and colors come from the palette instead of block_color
VoxPalette :: [256][3]f32

greedy_mesh_volume :: proc(g: VoxelGrid, palette: ^VoxPalette = nil) -> MeshData {
    return greedy_mesh_region(g, {0, 0, 0}, {g.width, g.height, g.depth}, palette)
}

// meshes the box [origin, origin+dims) of g. vertex positions are relative to origin.
// blocks outside the box are still read, so faces hidden by a neighbouring chunk are culled,
// but a face is only emitted by the chunk that owns its solid block (no duplicates at borders)
greedy_mesh_region :: proc(g: VoxelGrid, origin, dims: [3]int, palette: ^VoxPalette = nil) -> MeshData {
    mesh: MeshData

    // sweep each of the 3 axes, both directions (+/-) => 6 total passes
    for axis in 0..<3 {
        u := (axis + 1) % 3
        v := (axis + 2) % 3

        x: [3]int // local to the region

        w_dim := dims[u]
        h_dim := dims[v]
        mask := make([]MaskCell, w_dim * h_dim)
        defer delete(mask)

        for back in 0..<2 { // back=0 -> positive direction, back=1 -> negative direction
            for x[axis] = -1; x[axis] < dims[axis]; {
                // build mask for this slice
                n := 0
                for x[v] = 0; x[v] < h_dim; x[v] += 1 {
                    for x[u] = 0; x[u] < w_dim; x[u] += 1 {
                        xb := x
                        xb[axis] += 1
                        wa := origin + x
                        wb := origin + xb
                        a := voxel_grid_get(g, wa.x, wa.y, wa.z)
                        b := voxel_grid_get(g, wb.x, wb.y, wb.z)

                        cell: MaskCell
                        if back == 0 && x[axis] >= 0 && is_solid(a) && !is_solid(b) {
                            cell = {a, face_ao(g, wb, u, v, palette != nil)} // face pointing +axis, owned by block a
                        } else if back == 1 && xb[axis] < dims[axis] && is_solid(b) && !is_solid(a) {
                            cell = {b, face_ao(g, wa, u, v, palette != nil)} // face pointing -axis, owned by block b
                        }
                        mask[n] = cell
                        n += 1
                    }
                }

                x[axis] += 1

                // greedy-merge the mask into rectangles
                n = 0
                for j in 0..<h_dim {
                    i := 0
                    for i < w_dim {
                        if mask[n].block == .Air {
                            i += 1
                            n += 1
                            continue
                        }
                        cell := mask[n]

                        // extend width
                        w := 1
                        for i+w < w_dim && mask[n+w] == cell {
                            w += 1
                        }

                        // extend height
                        h := 1
                        outer: for j+h < h_dim {
                            for k in 0..<w {
                                if mask[n + k + h*w_dim] != cell {
                                    break outer
                                }
                            }
                            h += 1
                        }

                        // emit quad
                        base := x
                        base[u] = i
                        base[v] = j

                        du: [3]int; du[u] = w
                        dv: [3]int; dv[v] = h

                        emit_quad(&mesh, base, du, dv, axis, back == 1, cell, palette)

                        // clear mask cells we just consumed
                        for l in 0..<h {
                            for k in 0..<w {
                                mask[n + k + l*w_dim] = {}
                            }
                        }

                        i += w
                        n += w
                    }
                }
            }
        }
    }

    return mesh
}

// classic voxel AO: for each corner of the face, look at the two edge neighbours and the
// diagonal neighbour in the layer in front of the face (f = the air voxel the face looks into).
// corner order matches emit_quad: (-u,-v), (+u,-v), (+u,+v), (-u,+v)
face_ao :: proc(g: VoxelGrid, f: [3]int, u, v: int, palette_mode := false) -> (ao: [4]u8) {
    // with a palette the cells aren't BlockIDs, so every solid cell occludes (no water special case)
    occludes :: proc(id: BlockID, palette_mode: bool) -> bool { return palette_mode ? is_solid(id) : is_occluder(id) }
    corners := [4][2]int{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}
    for c, i in corners {
        du: [3]int; du[u] = c.x
        dv: [3]int; dv[v] = c.y
        p1 := f + du
        p2 := f + dv
        p3 := f + du + dv
        side1 := occludes(voxel_grid_get(g, p1.x, p1.y, p1.z), palette_mode)
        side2 := occludes(voxel_grid_get(g, p2.x, p2.y, p2.z), palette_mode)
        corner := occludes(voxel_grid_get(g, p3.x, p3.y, p3.z), palette_mode)
        if side1 && side2 {
            ao[i] = 0
        } else {
            ao[i] = u8(3 - int(side1) - int(side2) - int(corner))
        }
    }
    return
}

emit_quad :: proc(mesh: ^MeshData, base, du, dv: [3]int, axis: int, negate_face: bool, cell: MaskCell, palette: ^VoxPalette = nil) {
    p0 := [3]f32{f32(base.x), f32(base.y), f32(base.z)}
    p1 := p0 + [3]f32{f32(du.x), f32(du.y), f32(du.z)}
    p2 := p1 + [3]f32{f32(dv.x), f32(dv.y), f32(dv.z)}
    p3 := p0 + [3]f32{f32(dv.x), f32(dv.y), f32(dv.z)}

    normal: [3]f32
    normal[axis] = negate_face ? -1 : 1

    color := palette != nil ? palette[u8(cell.block)] : block_color(cell.block)
    base_index := u32(len(mesh.vertices) / 9)

    a := cell.ao
    corners := negate_face ? [4][3]f32{p0, p3, p2, p1} : [4][3]f32{p0, p1, p2, p3}
    aos     := negate_face ? [4]u8{a[0], a[3], a[2], a[1]} : a

    curve := AO_CURVE
    for c, i in corners {
        shade := color * curve[aos[i]]
        append(&mesh.vertices, c.x, c.y, c.z, normal.x, normal.y, normal.z, shade.r, shade.g, shade.b)
    }

    // split along the brighter diagonal so a dark corner stays a corner instead of a streak
    if int(aos[0]) + int(aos[2]) < int(aos[1]) + int(aos[3]) {
        append(&mesh.indices,
            base_index+0, base_index+1, base_index+3,
            base_index+1, base_index+2, base_index+3,
        )
    } else {
        append(&mesh.indices,
            base_index+0, base_index+1, base_index+2,
            base_index+2, base_index+3, base_index+0,
        )
    }
}
