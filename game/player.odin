package game

import "core:math"
import "core:math/linalg"
import "../src"
import "../src/input"
import ecs "../odecs/src"
import "../src/components"
import "game_components"

PLAYER_SIZE    :: 0.8  // cube edge length in world units (one block = 1)
PLAYER_GRAVITY :: 25.0
PLAYER_JUMP    :: 8.0
PLAYER_STEP    :: 1.0  // highest ledge the player walks up without jumping

Player :: game_components.Player

// the player is an entity with Position (bottom center of the cube), Model and Player.
// player_spawn puts it on the terrain once the world exists
player_init :: proc(app: ^App) {
	mesh := player_cube_mesh()
	defer delete(mesh.vertices)
	defer delete(mesh.indices)

	app.player_entity = ecs.add_entity(app.world,
		components.Position{0.5, 0, 0.5},
		components.Model{src.model_init(mesh.vertices, mesh.indices)},
		Player{speed = 6},
	)
}

// the player's components; fetch these again after adding or removing entities
player_get :: proc(app: ^App) -> (p: ^Player, pos: ^components.Position) {
	return ecs.get_component(app.world, app.player_entity, Player), ecs.get_component(app.world, app.player_entity, components.Position)
}

player_position :: proc(app: ^App) -> [3]f32 {
	_, pos := player_get(app)
	return {pos.x, pos.y, pos.z}
}

// puts the player on top of the terrain at x, z
player_spawn :: proc(app: ^App, x, z: f32) {
	terrain_ensure_generated(&app.terrain, int(math.floor(x)), int(math.floor(z)))
	p, pos := player_get(app)
	pos^ = {x, player_floor(&app.terrain, x, z), z}
	p.velocity_y = 0
}

player_update :: proc(app: ^App) {
	p, pos := player_get(app)
	position := [3]f32{pos.x, pos.y, pos.z}
	defer pos^ = {position.x, position.y, position.z}
	cam := &app.camera
	dt := app.dt

	// wait for the ground to stream in instead of falling through it
	if !terrain_loaded(&app.terrain, int(math.floor(position.x)), int(math.floor(position.z))) do return

	// WASD moves relative to where the camera looks
	forward := linalg.normalize([3]f32{cam.front.x, 0, cam.front.z})
	right := linalg.normalize(linalg.cross(forward, cam.up))

	move: [3]f32
	if input.is_key_down(cam.window_handle, input.KEY_W) do move += forward
	if input.is_key_down(cam.window_handle, input.KEY_S) do move -= forward
	if input.is_key_down(cam.window_handle, input.KEY_D) do move += right
	if input.is_key_down(cam.window_handle, input.KEY_A) do move -= right

	if linalg.length(move) > 0 {
		move = linalg.normalize(move)
		p.facing = math.atan2(move.x, move.z)

		// move each axis separately so the cube slides along walls instead of sticking
		step := move * p.speed * dt
		player_try_move(app, p, &position, {step.x, 0, 0})
		player_try_move(app, p, &position, {0, 0, step.z})
	}

	if p.on_ground && input.is_key_down(cam.window_handle, input.KEY_SPACE) {
		p.velocity_y = PLAYER_JUMP
		p.on_ground = false
	}

	p.velocity_y -= PLAYER_GRAVITY * dt
	position.y += p.velocity_y * dt

	floor := player_floor(&app.terrain, position.x, position.z)
	p.on_ground = position.y <= floor
	if p.on_ground {
		position.y = floor
		p.velocity_y = 0
	}
}

player_try_move :: proc(app: ^App, p: ^Player, position: ^[3]f32, delta: [3]f32) {
	next := position^ + delta
	if !terrain_loaded(&app.terrain, int(math.floor(next.x)), int(math.floor(next.z))) do return // edge of the loaded world

	floor := player_floor(&app.terrain, next.x, next.z)
	if floor > position.y + PLAYER_STEP do return // wall

	position^ = next
	if p.on_ground && floor > position.y do position.y = floor // step up
}

// highest terrain surface under any corner of the cube
player_floor :: proc(t: ^Terrain, x, z: f32) -> f32 {
	h :: PLAYER_SIZE * 0.5 - 0.01
	floor := 0
	for corner in ([4][2]f32{{-h, -h}, {h, -h}, {-h, h}, {h, h}}) {
		bx := int(math.floor(x + corner.x))
		bz := int(math.floor(z + corner.y))
		floor = max(floor, terrain_get_ground(t, bx, bz))
	}
	return f32(floor)
}

player_transform :: proc(p: Player, pos: components.Position) -> matrix[4, 4]f32 {
	return linalg.matrix4_translate([3]f32{pos.x, pos.y, pos.z}) * linalg.matrix4_rotate(p.facing, [3]f32{0, 1, 0})
}

// unit cube with its base at y=0; the +z face is lighter so you can see which way it faces
player_cube_mesh :: proc() -> MeshData {
	mesh: MeshData
	s :: PLAYER_SIZE * 0.5
	body := [3]f32{0.85, 0.25, 0.2}
	front := [3]f32{1.0, 0.85, 0.3}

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
