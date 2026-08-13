#+feature dynamic-literals
package game

import "core:fmt"
import "core:math/linalg"
import "vendor:glfw"

import ecs "../odecs/src"
import im "../odin-imgui"
import "../odin-imgui/imgui_impl_glfw"
import "../odin-imgui/imgui_impl_opengl3"
import "../src"
import "../src/components"

App :: struct {
	world:          ^ecs.World,
	shader:         src.Shader,
	outline_shader: src.Shader,
	camera:         src.Camera,
	dt:             f32,
	width:          f32,
	height:         f32,
	window_handle:  glfw.WindowHandle,
	color:          src.Color,
	noise_switch_event:          src.Signal(NoiseSwitchEvent),
	seed:		   i32,
	temp_seed:	   i32,
	moisture_seed:	   i32,
}

NoiseSwitchEvent :: struct{
	message: string,
	app: ^App,
}
TestEvent :: struct {
	message: string,
}
game_init :: proc(app: ^App) {
	app.world = ecs.create_world()

	vertex_shader := string(#load("shaders/vertex.glsl"))
	fragment_shader := string(#load("shaders/fragment.glsl"))

	app.shader = src.shader_init(vertex_shader, fragment_shader)

	outline_vertex_shader := string(#load("shaders/outline_vertex.glsl"))
	outline_fragment_shader := string(#load("shaders/outline_fragment.glsl"))

	app.outline_shader = src.shader_init(outline_vertex_shader, outline_fragment_shader)

	app.camera = src.camera_init(app.width / app.height, app.window_handle)

	

	app.color = src.Color{0.5, 0.8, 0.98, 1}

	src.signal_connect(&app.noise_switch_event, proc(e: NoiseSwitchEvent) {
		for arch in ecs.query(e.app.world, {components.Position}){
			for i in 0..<len(arch.entities){
				ecs.remove_entity(e.app.world, arch.entities[i])
			}
		}
		grid := voxel_grid_from_heightmap_biomed(512, 512, 4, int(e.app.seed), int(e.app.temp_seed), int(e.app.moisture_seed))
		mesh := greedy_mesh_volume(grid)

		terrain_model := src.model_init(mesh.vertices, mesh.indices)

		model := components.Model{terrain_model}

		ecs.add_entity(e.app.world, components.Position{0, 0, 0}, model)
		place_trees(e.app, &grid, 10000)
		fmt.println("Message: ", e.message)
	})

	src.signal_emit(&app.noise_switch_event, NoiseSwitchEvent{"Noise switch button clicked!", app})

    ui_init()
	//io.ConfigFlags += {.ViewportsEnable}

	style := im.GetStyle()
	style.WindowRounding = 0
	style.Colors[im.Col.WindowBg].w = 1

	im.StyleColorsDark()
    //im.DockSpaceOverViewport();

	imgui_impl_glfw.InitForOpenGL(app.window_handle, true)
	imgui_impl_opengl3.Init("#version 150")
}

game_update :: proc(app: ^App) {
	src.camera_update(&app.camera, app.dt)
	src.camera_update_front(&app.camera)

	//src.signal_emit(&app.event, TestEvent{"Hello, world!"})
}

game_draw :: proc(app: ^App) {
	src.renderer_clear_color(app.color)
	src.renderer_start()

	view := src.camera_view(app.camera)
	proj := src.camera_projection(app.camera)

	// Post Processing Outline Pass Start
	src.cull_face(src.FACE_FRONT)
	src.use_shader(app.outline_shader)
	src.shader_load_uniform_matrix(app.outline_shader, "uView", view)
	src.shader_load_uniform_matrix(app.outline_shader, "uProjection", proj)
	for arch in ecs.query(app.world, {components.Position, components.Model}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			model_mat := linalg.matrix4_translate(
				[3]f32{positions[i].x, positions[i].y, positions[i].z},
			)
			//src.shader_load_uniform_matrix(app.outline_shader, "uModel", model_mat)
			src.model_draw(models[i].value, model_mat, app.outline_shader)
		}
	}
	src.renderer_flush()
	src.cull_face(src.FACE_BACK) // restore normal culling

	// Post Processing Outline Pass End

	// Normal Pass Start
	src.use_shader(app.shader)

	// per-frame, not per-object (view/proj are the same for all draws):
	src.shader_load_uniform_matrix(app.shader, "uView", view)
	src.shader_load_uniform_matrix(app.shader, "uProjection", proj)

	// set once (or whenever light changes), rarely per-frame:
	src.shader_load_uniform_vec3(app.shader, "uLightDir", linalg.normalize([3]f32{0.1, -1.0, 0.1}))
	src.shader_load_uniform_vec3(app.shader, "uLightColor", {1.0, 1.0, 1.0})
	src.shader_load_uniform_vec3(app.shader, "uAmbientColor", {0.35, 0.35, 0.4})
	//src.model_draw(app.terrain_model)

	for arch in ecs.query(app.world, {components.Position, components.Model}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			model_mat := linalg.matrix4_translate(
				[3]f32{positions[i].x, positions[i].y, positions[i].z},
			)
			//src.shader_load_uniform_matrix(app.shader, "uModel", model_mat)
			src.model_draw(models[i].value, model_mat, app.shader)	
		}
	}
	// Normal Pass End
	src.renderer_end()
    
	ui_draw(app)
}
