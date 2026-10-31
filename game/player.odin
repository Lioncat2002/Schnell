package game

import "core:math"
import "core:math/linalg"
import "../src"
import "../src/input"

PLAYER_SIZE    :: 0.8  // cube edge length in world units (one block = 1)
PLAYER_GRAVITY :: 25.0
PLAYER_JUMP    :: 8.0
PLAYER_STEP    :: 1.0  // highest ledge the player walks up without jumping

Player :: struct {
	position:   [3]f32, // bottom center of the cube
	velocity_y: f32,
	on_ground:  bool,
	facing:     f32, // radians around y, follows the movement direction
	speed:      f32,
	model:      src.Model,
}

player_init :: proc(app: ^App) {
	mesh := player_cube_mesh()
	defer delete(mesh.vertices)
	defer delete(mesh.indices)

	app.player = Player {
		speed = 6,
		model = src.model_init(mesh.vertices, mesh.indices),
	}
	player_spawn(app, 0.5, 0.5)
}

// puts the player on top of the terrain at x, z
player_spawn :: proc(app: ^App, x, z: f32) {
	terrain_ensure_generated(&app.terrain, int(math.floor(x)), int(math.floor(z)))
	app.player.position = {x, player_floor(&app.terrain, x, z), z}
	app.player.velocity_y = 0
}

player_update :: proc(app: ^App) {
	p := &app.player
	cam := &app.camera
	dt := app.dt

	// wait for the ground to stream in instead of falling through it
	if !terrain_loaded(&app.terrain, int(math.floor(p.position.x)), int(math.floor(p.position.z))) do return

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
		player_try_move(app, {step.x, 0, 0})
		player_try_move(app, {0, 0, step.z})
	}

	if p.on_ground && input.is_key_down(cam.window_handle, input.KEY_SPACE) {
		p.velocity_y = PLAYER_JUMP
		p.on_ground = false
	}

	p.velocity_y -= PLAYER_GRAVITY * dt
	p.position.y += p.velocity_y * dt

	floor := player_floor(&app.terrain, p.position.x, p.position.z)
	p.on_ground = p.position.y <= floor
	if p.on_ground {
		p.position.y = floor
		p.velocity_y = 0
	}
}

player_try_move :: proc(app: ^App, delta: [3]f32) {
	p := &app.player
	next := p.position + delta
	if !terrain_loaded(&app.terrain, int(math.floor(next.x)), int(math.floor(next.z))) do return // edge of the loaded world

	floor := player_floor(&app.terrain, next.x, next.z)
	if floor > p.position.y + PLAYER_STEP do return // wall

	p.position = next
	if p.on_ground && floor > p.position.y do p.position.y = floor // step up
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

player_transform :: proc(p: Player) -> matrix[4, 4]f32 {
	return linalg.matrix4_translate(p.position) * linalg.matrix4_rotate(p.facing, [3]f32{0, 1, 0})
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
