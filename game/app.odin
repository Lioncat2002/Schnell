#+feature dynamic-literals
package game

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:math/linalg"
import "vendor:glfw"

import ecs "../odecs/src"
import im "../odin-imgui"
import "../odin-imgui/imgui_impl_glfw"
import "../odin-imgui/imgui_impl_opengl3"
import "../src"
import "../src/components"
import "game_components"
import "../sim"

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
	terrain:	   Terrain, // chunk data around the player (shared sim code, same as the server's)
	chunk_jobs:     sim.ChunkJobs, // worker threads generating chunks
	streaming:      ChunkStreaming, // which chunks are meshed, and their GPU side
	local:          LocalPrediction, // the local player's movement state
	player_entity:  ecs.EntityID, // the local player's drawing entity: Position, Model, Facing, LocalPlayer
	net:            NetClient,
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
	app.render_distance = 800
	app.seed = 57

	

	app.color = src.Color{0.5, 0.8, 0.98, 1}

	// trees are stamped into the chunks from these templates (the server builds the same ones)
	sim.tree_templates_init()
	sim.chunk_jobs_start(&app.chunk_jobs)

	src.signal_connect(&app.noise_switch_event, proc(e: NoiseSwitchEvent) {
		// frees all chunks (and their trees); terrain_update streams the new world back in
		terrain_reset(e.app, int(e.app.seed))
		pos := player_position(e.app)
		player_spawn(e.app, pos.x, pos.z) // back on top of the new terrain
		fmt.println("Message: ", e.message)
	})

	player_init(app) // before the first world reset, which spawns the player on the terrain
	src.signal_emit(&app.noise_switch_event, NoiseSwitchEvent{"Noise switch button clicked!", app})

	// multiplayer: -connect:host[:port] (default 127.0.0.1:7777), -name:you, -offline.
	// these also fill in the multiplayer panel. until the server answers (or with no server),
	// the game plays offline
	address := "schnell.fly.dev"
	port := sim.DEFAULT_PORT
	name := fmt.aprintf("player%d", rand.int_max(10000))
	for arg in os.args[1:] {
		switch {
		case arg == "-offline":
			address = ""
		case strings.has_prefix(arg, "-connect:"):
			host_port := arg[len("-connect:"):]
			if i := strings.last_index_byte(host_port, ':'); i >= 0 {
				address = host_port[:i]
				port, _ = strconv.parse_int(host_port[i + 1:])
			} else {
				address = host_port
			}
		case strings.has_prefix(arg, "-name:"):
			name = arg[len("-name:"):]
		}
	}
	net_init(app)
	ui_multiplayer_defaults(address != "" ? address : "127.0.0.1", port, name)
	if address != "" do net_connect(app, address, port, name)

	// test: tree_v2.vox at the world origin, standing on the terrain (1 voxel = 1 block)
	if vox_test, ok := vox_mesh_from_data(#load("res/test_house.vox"), 1); ok {
		sim.terrain_ensure_generated(&app.terrain, 0, 0)
		y := f32(sim.terrain_get_floor(&app.terrain, 0, 0))
		ecs.add_entity(app.world, components.Position{0, y, 0}, components.Model{src.model_init(vox_test.vertices, vox_test.indices)})
		delete(vox_test.vertices)
		delete(vox_test.indices)
	}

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
	net_update(app) // snapshots first, so prediction continues from the corrected state
	player_update(app)
	camera_update(app)
	terrain_update(app)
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
	// the player is in the query above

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
	center := player_position(app)
	src.shader_load_uniform_vec3(app.shader, "uFogCenter", center)
	src.shader_load_uniform_float(app.shader, "uFogStart", app.render_distance * 0.7)
	src.shader_load_uniform_float(app.shader, "uFogEnd", app.render_distance)

	// each kind of entity is drawn by its own query, told apart by its tag component

	// terrain chunks: culled by their whole footprint, not just the corner position
	for arch in ecs.query(app.world, {components.Position, components.Model, game_components.TerrainChunk}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			origin := [3]f32{positions[i].x, positions[i].y, positions[i].z}
			if chunk_distance(origin, center) > app.render_distance do continue
			src.model_draw(models[i].value, linalg.matrix4_translate(origin), app.shader)
		}
	}

	// players (local and remote): rotated to face where they walk
	for arch in ecs.query(app.world, {components.Position, components.Model, game_components.Facing}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)
		facings := ecs.get_table(app.world, arch, game_components.Facing)

		for i in 0 ..< len(models) {
			src.model_draw(models[i].value, player_transform(facings[i], positions[i]), app.shader)
		}
	}

	// everything else with a model (trees)
	for arch in ecs.query(app.world, {components.Position, components.Model, ecs.none(game_components.TerrainChunk, game_components.Facing)}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			pos := [3]f32{positions[i].x, positions[i].y, positions[i].z}
			if linalg.length(pos.xz - center.xz) > app.render_distance do continue
			model_mat := linalg.matrix4_translate(pos)
			//src.shader_load_uniform_matrix(app.shader, "uModel", model_mat)
			src.model_draw(models[i].value, model_mat, app.shader)	
		}
	}
	// Normal Pass End
	src.renderer_end()
    
	ui_draw(app)
}

game_shutdown :: proc(app: ^App) {
	net_shutdown(app) // tells the server we left, so it saves our position
	sim.chunk_jobs_stop(&app.chunk_jobs)
}
