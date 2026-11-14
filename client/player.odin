package client

import "core:math/linalg"
import "../engine"
import "../engine/input"
import ecs "../odecs/src"
import "../engine/components"
import "game_components"
import "../sim"
import im "../odin-imgui"

// the local player. movement runs in fixed sim.TICK_DT steps through sim.player_simulate, the same
// code the server runs. online, every step's input is also sent to the server and kept until the
// server confirms it (see net_client.odin); offline, the prediction is simply the truth.
// the ECS entity (Position, Model, Facing, LocalPlayer) is only for drawing and is written each frame.

PLAYER_SIZE :: sim.PLAYER_SIZE

LocalPrediction :: struct {
	state:       sim.PlayerState,
	prev_state:  sim.PlayerState, // state one tick earlier, for smooth drawing between ticks
	accumulator: f32,
	next_seq:    u32,
	pending:     [dynamic]sim.PlayerInput, // sent but not yet confirmed by the server
}

MAX_PENDING_INPUTS :: 300 // ~5 seconds; if the server stops answering, the oldest are dropped

player_init :: proc(app: ^App) {
	mesh := player_cube_mesh({0.85, 0.25, 0.2}, {1.0, 0.85, 0.3})
	defer delete(mesh.vertices)
	defer delete(mesh.indices)

	app.local.state = {position = {0.5, 0, 0.5}, speed = sim.PLAYER_SPEED}
	app.player_entity = ecs.add_entity(app.world,
		components.Position{0.5, 0, 0.5},
		components.Model{engine.model_init(mesh.vertices, mesh.indices)},
		game_components.Facing{},
		game_components.LocalPlayer{},
	)
}

// puts the player on top of the terrain at x, z (offline; online the server decides)
player_spawn :: proc(app: ^App, x, z: f32) {
	speed := app.local.state.speed
	app.local.state = sim.player_spawn_state(&app.terrain, x, z)
	app.local.state.speed = speed
	app.local.prev_state = app.local.state
}

// the latest simulated position
player_position :: proc(app: ^App) -> [3]f32 {
	return app.local.state.position
}

// position blended between the last two ticks, so movement looks smooth at any frame rate
player_render_position :: proc(app: ^App) -> [3]f32 {
	alpha := app.local.accumulator / sim.TICK_DT
	return linalg.lerp(app.local.prev_state.position, app.local.state.position, alpha)
}

player_update :: proc(app: ^App) {
	l := &app.local
	l.accumulator = min(l.accumulator + app.dt, 0.25) // after a long hitch, don't simulate seconds of catch-up

	for l.accumulator >= sim.TICK_DT {
		l.accumulator -= sim.TICK_DT

		l.next_seq += 1
		in_ := player_sample_input(app)
		in_.seq = l.next_seq

		sim.terrain_ensure_around(&app.terrain, l.state.position)
		l.prev_state = l.state
		sim.player_simulate(&app.terrain, &l.state, in_, sim.TICK_DT)

		if net_online(app) {
			if len(l.pending) >= MAX_PENDING_INPUTS do ordered_remove(&l.pending, 0)
			append(&l.pending, in_)
			net_send_inputs(app)
		}
	}

	// draw where the simulation is
	pos := ecs.get_component(app.world, app.player_entity, components.Position)
	facing := ecs.get_component(app.world, app.player_entity, game_components.Facing)
	p := player_render_position(app)
	pos^ = {p.x, p.y, p.z}
	facing.radians = l.state.facing
}

// WASD relative to where the camera looks, as a world-space x/z direction
player_sample_input :: proc(app: ^App) -> sim.PlayerInput {
	if im.GetIO().WantCaptureKeyboard do return {} // typing into the UI
	cam := &app.camera
	forward := linalg.normalize([2]f32{cam.front.x, cam.front.z})
	right := [2]f32{-forward.y, forward.x}

	move: [2]f32
	if input.is_key_down(cam.window_handle, input.KEY_W) do move += forward
	if input.is_key_down(cam.window_handle, input.KEY_S) do move -= forward
	if input.is_key_down(cam.window_handle, input.KEY_D) do move += right
	if input.is_key_down(cam.window_handle, input.KEY_A) do move -= right
	if linalg.length(move) > 0 do move = linalg.normalize(move)

	return {move = move, jump = input.is_key_down(cam.window_handle, input.KEY_SPACE)}
}

player_transform :: proc(facing: game_components.Facing, pos: components.Position) -> matrix[4, 4]f32 {
	return linalg.matrix4_translate([3]f32{pos.x, pos.y, pos.z}) * linalg.matrix4_rotate(facing.radians, [3]f32{0, 1, 0})
}

// unit cube with its base at y=0; the +z face uses the front color so you can see which way it faces
player_cube_mesh :: proc(body, front: [3]f32) -> MeshData {
	mesh: MeshData
	s :: PLAYER_SIZE * 0.5

	// normal, then the 4 corners counter-clockwise when seen from outside
	faces := [6]struct{ n: [3]f32, c: [4][3]f32 } {
		{{ 1, 0, 0}, {{ s, 0,  s}, { s, 0, -s}, { s, 2*s, -s}, { s, 2*s,  s}}},
		{{-1, 0, 0}, {{-s, 0, -s}, {-s, 0,  s}, {-s, 2*s,  s}, {-s, 2*s, -s}}},
		{{ 0, 1, 0}, {{-s, 2*s, s}, { s, 2*s, s}, { s, 2*s, -s}, {-s, 2*s, -s}}},
		{{ 0,-1, 0}, {{-s, 0, -s}, { s, 0, -s}, { s, 0,  s}, {-s, 0,  s}}},
		{{ 0, 0, 1}, {{-s, 0,  s}, { s, 0,  s}, { s, 2*s,  s}, {-s, 2*s,  s}}},
		{{ 0, 0,-1}, {{ s, 0, -s}, {-s, 0, -s}, {-s, 2*s, -s}, { s, 2*s, -s}}},
	}

	for f in faces {
		color := f.n.z > 0 ? front : body
		base := u32(len(mesh.vertices) / 9)
		for c in f.c {
			append(&mesh.vertices, c.x, c.y, c.z, f.n.x, f.n.y, f.n.z, color.r, color.g, color.b)
		}
		append(&mesh.indices, base+0, base+1, base+2, base+2, base+3, base+0)
	}
	return mesh
}
