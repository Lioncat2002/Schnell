package game

MeshData :: struct {
    vertices: [dynamic]f32, // pos(3) normal(3) color(3)
    indices:  [dynamic]u32,
}

block_color :: proc(id: BlockID) -> [3]f32 {
    switch id {
    case .Grass: return {0.463, 0.722, 0.275}
    case .Dirt:  return {0.45, 0.28, 0.13}
    case .Sand:  return {0.9, 0.8, 0.6}
    case .Stone: return {0.5, 0.5, 0.5}
    case .Water: return {0.2, 0.4, 0.8}
    case .Air:   return {0,0,0}
    case .Snow:  return {1,1,1}
    }
    return {1,0,1}
}

is_solid :: proc(id: BlockID) -> bool { return id != .Air }

greedy_mesh_volume :: proc(g: VoxelGrid) -> MeshData {
    mesh: MeshData
    dims := [3]int{g.width, g.height, g.depth}

    // sweep each of the 3 axes, both directions (+/-) => 6 total passes
    for axis in 0..<3 {
        u := (axis + 1) % 3
        v := (axis + 2) % 3

        x: [3]int
        q: [3]int
        q[axis] = 1

        w_dim := dims[u]
        h_dim := dims[v]
        mask := make([]BlockID, w_dim * h_dim)
        mask_back := make([]bool, w_dim * h_dim) // true = this quad faces backward (-axis)
        defer delete(mask)
        defer delete(mask_back)

        for back in 0..<2 { // back=0 -> positive direction, back=1 -> negative direction
            for x[axis] = -1; x[axis] < dims[axis]; {
                // build mask for this slice
                n := 0
                for x[v] = 0; x[v] < h_dim; x[v] += 1 {
                    for x[u] = 0; x[u] < w_dim; x[u] += 1 {
                        a := get_block_axis(g, x, axis, u, v)
                        xb := x
                        xb[axis] += 1
                        b := get_block_axis(g, xb, axis, u, v)

                        solid_a := is_solid(a)
                        solid_b := is_solid(b)

                        if solid_a == solid_b {
                            mask[n] = .Air // no visible face here
                        } else if back == 0 && solid_a {
                            mask[n] = a // face pointing +axis, owned by block a
                        } else if back == 1 && solid_b {
                            mask[n] = b // face pointing -axis, owned by block b
                        } else {
                            mask[n] = .Air
                        }
                        n += 1
                    }
                }

                x[axis] += 1

                // greedy-merge the mask into rectangles
                n = 0
                for j in 0..<h_dim {
                    i := 0
                    for i < w_dim {
                        if mask[n] == .Air {
                            i += 1
                            n += 1
                            continue
                        }
                        block := mask[n]

                        // extend width
                        w := 1
                        for i+w < w_dim && mask[n+w] == block {
                            w += 1
                        }

                        // extend height
                        h := 1
                        outer: for j+h < h_dim {
                            for k in 0..<w {
                                if mask[n + k + h*w_dim] != block {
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

                        emit_quad(&mesh, base, du, dv, axis, back == 1, block)

                        // clear mask cells we just consumed
                        for l in 0..<h {
                            for k in 0..<w {
                                mask[n + k + l*w_dim] = .Air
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

get_block_axis :: proc(g: VoxelGrid, x: [3]int, axis, u, v: int) -> BlockID {
    pos: [3]int
    pos[axis] = x[axis]
    pos[u] = x[u]
    pos[v] = x[v]
    return voxel_grid_get(g, pos.x, pos.y, pos.z)
}

emit_quad :: proc(mesh: ^MeshData, base, du, dv: [3]int, axis: int, negate_face: bool, block: BlockID) {
    p0 := [3]f32{f32(base.x), f32(base.y), f32(base.z)}
    p1 := p0 + [3]f32{f32(du.x), f32(du.y), f32(du.z)}
    p2 := p1 + [3]f32{f32(dv.x), f32(dv.y), f32(dv.z)}
    p3 := p0 + [3]f32{f32(dv.x), f32(dv.y), f32(dv.z)}

    normal: [3]f32
    normal[axis] = negate_face ? -1 : 1

    color := block_color(block)
    base_index := u32(len(mesh.vertices) / 9)

    corners := negate_face ? [4][3]f32{p0, p3, p2, p1} : [4][3]f32{p0, p1, p2, p3}

    for c in corners {
        append(&mesh.vertices, c.x, c.y, c.z, normal.x, normal.y, normal.z, color.r, color.g, color.b)
    }

    append(&mesh.indices,
        base_index+0, base_index+1, base_index+2,
        base_index+2, base_index+3, base_index+0,
    )
}