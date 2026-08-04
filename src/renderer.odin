package src
import gl "vendor:OpenGL"
import "vendor:glfw"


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

renderer_end::proc(){

}