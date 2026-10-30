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
	tree_seed:	   i32,
	grid:		   VoxelGrid, // current terrain, used for player collision
	player:		   Player,
	chunks:		   [dynamic]Chunk,
	chunk_queue:	   [dynamic][2]int, // chunk coords still waiting to be meshed
	chunk_ready:	   [dynamic]bool,   // per chunk: meshed yet (trees on unmeshed ground are hidden)
	render_distance: f32, // chunks and trees further than this from the player aren't drawn
}

NoiseSwitchEvent :: struct{
	message: string,
	app: ^App,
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
	camera_init_isometric(&app.camera)
	app.render_distance = 120

	

	app.color = src.Color{0.5, 0.8, 0.98, 1}

	tree_models_init(u64(app.tree_seed))

	src.signal_connect(&app.noise_switch_event, proc(e: NoiseSwitchEvent) {
		for arch in ecs.query(e.app.world, {components.Position}){
			for i in 0..<len(arch.entities){
				ecs.remove_entity(e.app.world, arch.entities[i])
			}
		}
		delete(e.app.grid.blocks)
		e.app.grid = world_generate(WORLD_SIZE, WORLD_SIZE, WORLD_HEIGHT, int(e.app.seed))
		chunks_build(e.app)
		place_trees(e.app, &e.app.grid, TREE_ATTEMPTS)
		player_spawn(e.app, e.app.player.position.x, e.app.player.position.z) // back on top of the new terrain
		fmt.println("Message: ", e.message)
	})

	src.signal_emit(&app.noise_switch_event, NoiseSwitchEvent{"Noise switch button clicked!", app})
	player_init(app)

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
	player_update(app)
	camera_update(app)
	chunks_update(app)
}

game_draw :: proc(app: ^App) {
	src.renderer_clear_color(app.color)
	src.renderer_start()

	view := src.camera_view(app.camera)
	proj := src.camera_projection(app.camera)

	// Post Processing Outline Pass Start
	/*src.cull_face(src.FACE_FRONT)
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
	src.model_draw(app.player.model, player_transform(app.player), app.outline_shader)

	src.renderer_flush()
	src.cull_face(src.FACE_BACK) // restore normal culling
*/
	// Post Processing Outline Pass End

	// Normal Pass Start
	src.use_shader(app.shader)

	// per-frame, not per-object (view/proj are the same for all draws):
	src.shader_load_uniform_matrix(app.shader, "uView", view)
	src.shader_load_uniform_matrix(app.shader, "uProjection", proj)
	// lighting uniforms
	src.shader_load_uniform_vec3(app.shader, "uLightDir", linalg.normalize([3]f32{-0.4, -1.0, -0.3}))
	src.shader_load_uniform_vec3(app.shader, "uLightColor", {1.0, 1.0, 1.0})
	src.shader_load_uniform_vec3(app.shader, "uAmbientColor", {0.35, 0.35, 0.4})
	// fog fades things out before they hit the render distance, so culling doesn't pop
	src.shader_load_uniform_vec3(app.shader, "uFogColor", {app.color.r, app.color.g, app.color.b})
	src.shader_load_uniform_vec3(app.shader, "uFogCenter", app.player.position)
	src.shader_load_uniform_float(app.shader, "uFogStart", app.render_distance * 0.7)
	src.shader_load_uniform_float(app.shader, "uFogEnd", app.render_distance)

	center := app.player.position
	for c in app.chunks {
		if chunk_distance(c, center) > app.render_distance do continue
		src.model_draw(c.model, linalg.matrix4_translate(c.origin), app.shader)
	}

	for arch in ecs.query(app.world, {components.Position, components.Model}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			pos := [3]f32{positions[i].x, positions[i].y, positions[i].z}
			if linalg.length(pos.xz - center.xz) > app.render_distance do continue
			if !chunk_ready_at(app, pos) do continue // don't float over ground that isn't meshed yet
			model_mat := linalg.matrix4_translate(pos)
			//src.shader_load_uniform_matrix(app.shader, "uModel", model_mat)
			src.model_draw(models[i].value, model_mat, app.shader)	
		}
	}
	src.model_draw(app.player.model, player_transform(app.player), app.shader)
	// Normal Pass End
	src.renderer_end()
    
	ui_draw(app)
}
