package engine
import gl "vendor:OpenGL"

Model::struct{
    VAO: u32,
    VBO: u32,
    EBO: u32,
    index_count: i32,
}


model_init :: proc(vertices: [dynamic]f32, indices: [dynamic]u32) -> Model {
    m := Model{}
    m.index_count = i32(len(indices))

    gl.GenVertexArrays(1, &m.VAO)
    gl.BindVertexArray(m.VAO)

    gl.GenBuffers(1, &m.VBO)
    gl.BindBuffer(gl.ARRAY_BUFFER, m.VBO)
    gl.BufferData(gl.ARRAY_BUFFER, len(vertices) * size_of(f32), raw_data(vertices), gl.STATIC_DRAW)

    gl.GenBuffers(1, &m.EBO)
    gl.BindBuffer(gl.ELEMENT_ARRAY_BUFFER, m.EBO)
    gl.BufferData(gl.ELEMENT_ARRAY_BUFFER, len(indices) * size_of(u32), raw_data(indices), gl.STATIC_DRAW)

    gl.VertexAttribPointer(0, 3, gl.FLOAT, gl.FALSE, 9 * size_of(f32), 0)                    // position
    gl.VertexAttribPointer(1, 3, gl.FLOAT, gl.FALSE, 9 * size_of(f32), 3 * size_of(f32))     // normal
    gl.VertexAttribPointer(2, 3, gl.FLOAT, gl.FALSE, 9 * size_of(f32), 6 * size_of(f32))     // color
    gl.EnableVertexAttribArray(0)
    gl.EnableVertexAttribArray(1)
    gl.EnableVertexAttribArray(2)

    return m
}

model_destroy :: proc(m: ^Model) {
    gl.DeleteBuffers(1, &m.VBO)
    gl.DeleteBuffers(1, &m.EBO)
    gl.DeleteVertexArrays(1, &m.VAO)
    m^ = {}
}

model_draw :: proc(m: Model, transform: matrix[4,4]f32, shader: Shader) {
    append(&commands, RenderCommand{m, transform, shader})
    //gl.BindVertexArray(m.VAO)
    //gl.DrawElements(gl.TRIANGLES, m.index_count, gl.UNSIGNED_INT, nil)
}
