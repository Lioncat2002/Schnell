package game
import "core:math/rand"
import "core:image/png"
import "vendor:cgltf"
import "core:fmt"

// CHANGED: now samples the palette texture using a UV coordinate,
// instead of reading base_color_factor (which this asset doesn't set meaningfully).
get_vertex_color :: proc(palette_pixels: []u8, palette_width, palette_channels: int, u: f32) -> [3]f32 {
    if palette_pixels == nil {
        return {1, 0, 1} // magenta = something's wrong, easy to spot
    }
    col := clamp(int(u * f32(palette_width - 1) + 0.5), 0, palette_width - 1)
    idx := col * palette_channels // confirmed RGB (no alpha) for this specific palette.png
    return {f32(palette_pixels[idx]) / 255.0, f32(palette_pixels[idx+1]) / 255.0, f32(palette_pixels[idx+2]) / 255.0}
}

load_gltf_mesh :: proc(path: string) -> MeshData {
    mesh: MeshData

    data,result := cgltf.parse_file({}, cstring(raw_data(path)))
    if result != .success {
        return mesh
    }
    defer cgltf.free(data)

    result = cgltf.load_buffers({}, data, cstring(raw_data(path)))
    if result != .success {
        return mesh
    }

    // NEW: decode the palette PNG once, before the primitive loop
    palette_pixels: []u8
    palette_width: int
    palette_channels: int
    if len(data.images) > 0 {
        bv := data.images[0].buffer_view
        if bv != nil {
            png_bytes := ([^]u8)(bv.buffer.data)[bv.offset : bv.offset + bv.size]
            img, err := png.load_from_bytes(png_bytes)
            if err == nil {
                palette_pixels = img.pixels.buf[:]
                palette_width = img.width
                palette_channels = img.channels
            } else {
                fmt.println("Failed to decode palette texture:", err)
            }
        }
    }

    for prim,prim_idx in data.meshes[0].primitives {
        pos_accessor: ^cgltf.accessor
        normal_accessor: ^cgltf.accessor
        uv_accessor: ^cgltf.accessor // NEW

        for i in 0..<len(prim.attributes) {
            attr := prim.attributes[i]
            if attr.type == .position {
                pos_accessor = attr.data
            } else if attr.type == .normal {
                normal_accessor = attr.data
            } else if attr.type == .texcoord { // NEW
                uv_accessor = attr.data
            }
        }

        vertex_count := pos_accessor.count
        index_offset := u32(len(mesh.vertices) / 9)
        for i in 0..<vertex_count {
            pos: [3]f32
            res:=cgltf.accessor_read_float(pos_accessor, uint(i), &pos[0], 3)
            if res != true {
                fmt.println("Error reading vertex position at index ", i)
                continue
            }
            normal: [3]f32
            if normal_accessor != nil {
                res=cgltf.accessor_read_float(normal_accessor, uint(i), &normal[0], 3)
                if res != true {
                    fmt.println("Error reading vertex normal at index ", i)
                    continue
                }
            }

            // CHANGED: sample palette via UV instead of get_primitive_color(prim, prim_idx)
            color := [3]f32{1, 0, 1}
            if uv_accessor != nil {
                uv: [2]f32
                res=cgltf.accessor_read_float(uv_accessor, uint(i), &uv[0], 2)
                if res != true {
                    fmt.println("Error reading vertex UV at index ", i)
                    continue
                }
                color = get_vertex_color(palette_pixels, palette_width, palette_channels, uv.x)
            }

            append(&mesh.vertices, pos.x, pos.y, pos.z, normal.x, normal.y, normal.z, color.r, color.g, color.b)
        }

        idx_accessor := prim.indices
        for i in 0..<idx_accessor.count {
            idx := cgltf.accessor_read_index(idx_accessor, uint(i))
            append(&mesh.indices,index_offset + u32(idx))
        }
    }

    return mesh
}

// picks a tree type for the biome; ok=false leaves the spot empty, which sets per-biome density
tree_type_for_biome :: proc(biome: BiomeType) -> (type: TreeType, ok: bool) {
    r := rand.float32()
    switch biome {
    case .Forest: // dense
        if r < 0.40 do return .Oak, true
        if r < 0.65 do return .Birch, true
        if r < 0.80 do return .Pine, true
    case .Plains: // scattered
        if r < 0.03 do return .Oak, true
        if r < 0.05 do return .Birch, true
    case .Tundra:
        if r < 0.12 do return .Pine, true
    case .Swamp:
        if r < 0.15 do return .Willow, true
    case .Desert:
        if r < 0.03 do return .Cactus, true
    case .Ocean:
        fallthrough
    }
    return {}, false
}