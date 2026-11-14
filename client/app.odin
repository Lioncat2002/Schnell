#+feature dynamic-literals
package client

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
import "../engine"
import "../engine/input"
import "../engine/components"
import "game_components"
import "../sim"

App :: struct {
	world:          ^ecs.World,
	shader:         engine.Shader,
	outline_shader: engine.Shader,
	camera:         engine.Camera,
	dt:             f32,
	width:          f32,
	height:         f32,
	window:  engine.Window,
	color:          engine.Color,
	noise_switch_event:          engine.Signal(NoiseSwitchEvent),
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

	app.shader = engine.shader_init(vertex_shader, fragment_shader)

	outline_vertex_shader := string(#load("shaders/outline_vertex.glsl"))
	outline_fragment_shader := string(#load("shaders/outline_fragment.glsl"))

	app.outline_shader = engine.shader_init(outline_vertex_shader, outline_fragment_shader)

	app.camera = engine.camera_init(app.width / app.height, app.window)
	camera_init_isometric(&app.camera)
	app.render_distance = 800
	app.seed = 57

	

	app.color = engine.Color{0.5, 0.8, 0.98, 1}

	// trees are stamped into the chunks from these templates (the server builds the same ones)
	sim.tree_templates_init()
	sim.structures_init() // .vox buildings stamped into the chunks (sim/structures.odin)
	sim.chunk_jobs_start(&app.chunk_jobs)

	engine.signal_connect(&app.noise_switch_event, proc(e: NoiseSwitchEvent) {
		// frees all chunks (and their trees); terrain_update streams the new world back in
		terrain_reset(e.app, int(e.app.seed))
		pos := player_position(e.app)
		player_spawn(e.app, pos.x, pos.z) // back on top of the new terrain
		fmt.println("Message: ", e.message)
	})

	player_init(app) // before the first world reset, which spawns the player on the terrain
	engine.signal_emit(&app.noise_switch_event, NoiseSwitchEvent{"Noise switch button clicked!", app})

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


    ui_init()
	//io.ConfigFlags += {.ViewportsEnable}

	style := im.GetStyle()
	style.WindowRounding = 0
	style.Colors[im.Col.WindowBg].w = 1

	im.StyleColorsDark()
    //im.DockSpaceOverViewport();

	imgui_impl_glfw.InitForOpenGL(app.window.handle, true) // ImGui's GLFW backend needs GLFW's handle
	input.install_scroll_callback(&app.window) // after ImGui's, which it keeps calling
	imgui_impl_opengl3.Init("#version 150")

	// capture the mouse for mouse-look (after ImGui exists: locking also tells ImGui to ignore the mouse)
	camera_set_cursor_locked(app, true)
}

game_update :: proc(app: ^App) {
	net_update(app) // snapshots first, so prediction continues from the corrected state
	player_update(app)
	camera_update(app)
	terrain_update(app)
}

game_draw :: proc(app: ^App) {
	engine.renderer_clear_color(app.color)
	engine.renderer_start()

	view := engine.camera_view(app.camera)
	proj := engine.camera_projection(app.camera)

	// Post Processing Outline Pass Start
	/*engine.cull_face(engine.FACE_FRONT)
	engine.use_shader(app.outline_shader)
	engine.shader_load_uniform_matrix(app.outline_shader, "uView", view)
	engine.shader_load_uniform_matrix(app.outline_shader, "uProjection", proj)
	for arch in ecs.query(app.world, {components.Position, components.Model}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			model_mat := linalg.matrix4_translate(
				[3]f32{positions[i].x, positions[i].y, positions[i].z},
			)
			//engine.shader_load_uniform_matrix(app.outline_shader, "uModel", model_mat)
			engine.model_draw(models[i].value, model_mat, app.outline_shader)
		}
	}
	// the player is in the query above

	engine.renderer_flush()
	engine.cull_face(engine.FACE_BACK) // restore normal culling
*/
	// Post Processing Outline Pass End

	// Normal Pass Start
	engine.use_shader(app.shader)

	// per-frame, not per-object (view/proj are the same for all draws):
	engine.shader_load_uniform_matrix(app.shader, "uView", view)
	engine.shader_load_uniform_matrix(app.shader, "uProjection", proj)
	// lighting uniforms
	engine.shader_load_uniform_vec3(app.shader, "uLightDir", linalg.normalize([3]f32{-0.4, -1.0, -0.3}))
	engine.shader_load_uniform_vec3(app.shader, "uLightColor", {1.0, 1.0, 1.0})
	engine.shader_load_uniform_vec3(app.shader, "uAmbientColor", {0.35, 0.35, 0.4})
	// fog fades things out before they hit the render distance, so culling doesn't pop
	engine.shader_load_uniform_vec3(app.shader, "uFogColor", {app.color.r, app.color.g, app.color.b})
	center := player_position(app)
	engine.shader_load_uniform_vec3(app.shader, "uFogCenter", center)
	engine.shader_load_uniform_float(app.shader, "uFogStart", app.render_distance * 0.7)
	engine.shader_load_uniform_float(app.shader, "uFogEnd", app.render_distance)

	// each kind of entity is drawn by its own query, told apart by its tag component

	// terrain chunks: culled by their whole footprint, not just the corner position
	for arch in ecs.query(app.world, {components.Position, components.Model, game_components.TerrainChunk}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)

		for i in 0 ..< len(models) {
			origin := [3]f32{positions[i].x, positions[i].y, positions[i].z}
			if chunk_distance(origin, center) > app.render_distance do continue
			engine.model_draw(models[i].value, linalg.matrix4_translate(origin), app.shader)
		}
	}

	// players (local and remote): rotated to face where they walk
	for arch in ecs.query(app.world, {components.Position, components.Model, game_components.Facing}) {
		positions := ecs.get_table(app.world, arch, components.Position)
		models := ecs.get_table(app.world, arch, components.Model)
		facings := ecs.get_table(app.world, arch, game_components.Facing)

		for i in 0 ..< len(models) {
			engine.model_draw(models[i].value, player_transform(facings[i], positions[i]), app.shader)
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
			//engine.shader_load_uniform_matrix(app.shader, "uModel", model_mat)
			engine.model_draw(models[i].value, model_mat, app.shader)	
		}
	}
	// Normal Pass End
	engine.renderer_end()
    
	ui_draw(app)
}

game_shutdown :: proc(app: ^App) {
	camera_set_cursor_locked(app, false) // give the cursor back
	net_shutdown(app) // tells the server we left, so it saves our position
	sim.chunk_jobs_stop(&app.chunk_jobs)
}
