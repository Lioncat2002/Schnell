package engine
import gl "vendor:OpenGL"
import "core:strings"
Shader :: struct{
    id: u32,
}

FACE_FRONT: u32 = gl.FRONT
FACE_BACK: u32 = gl.BACK

shader_init::proc(vertex_source: string, fragment_source: string) -> Shader {
    s := Shader{}
    ok:bool=false
    s.id, ok = gl.load_shaders_source(vertex_source, fragment_source)
    if !ok {
        panic("Failed to load shaders")
    }

    return s
}

use_shader::proc(s: Shader){
    gl.UseProgram(s.id)
}

shader_load_uniform_matrix::proc(s: Shader, name: string, m: matrix[4,4]f32){
    cname := strings.clone_to_cstring(name, context.temp_allocator)
    location := gl.GetUniformLocation(s.id, cname)
    m:=m // apparently we need this tom foolery so that the value can be passed
         // below
    gl.UniformMatrix4fv(location, 1, gl.FALSE, &m[0,0])
}

shader_load_uniform_vec3 :: proc(s: Shader, name: string, v: [3]f32) {
    cname := strings.clone_to_cstring(name, context.temp_allocator)
    loc := gl.GetUniformLocation(s.id, cname)
    v := v
    gl.Uniform3fv(loc, 1, &v[0])
}

shader_load_uniform_float :: proc(s: Shader, name: string, f: f32) {
    cname := strings.clone_to_cstring(name, context.temp_allocator)
    loc := gl.GetUniformLocation(s.id, cname)
    gl.Uniform1f(loc, f)
}

cull_face::proc(mode: u32){
    gl.CullFace(mode)
}