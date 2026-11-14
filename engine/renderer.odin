package engine
import gl "vendor:OpenGL"
import "vendor:glfw"

RenderCommand::struct{
    model: Model,
    transform: matrix[4,4]f32,
    shader: Shader,
}

commands: [dynamic]RenderCommand

renderer_init::proc(){
    gl.load_up_to(4,1, glfw.gl_set_proc_address)
}

renderer_clear_color::proc(c: Color) -> Color{
    gl.ClearColor(c.r, c.g, c.b, c.a)
    return c
}

renderer_start::proc(){
		gl.Clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT)
}

renderer_draw::proc(m: Model){

}

renderer_flush::proc(){
    for i in 0..<len(commands) {
        cmd := commands[i]
        gl.BindVertexArray(cmd.model.VAO)
        shader_load_uniform_matrix(cmd.shader, "uModel", cmd.transform)
        gl.DrawElements(gl.TRIANGLES, cmd.model.index_count, gl.UNSIGNED_INT, nil)
    }
    clear(&commands)
}

renderer_end::proc(){
    renderer_flush()
}