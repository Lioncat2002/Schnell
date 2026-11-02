package sim

import "core:math"
import "core:math/linalg"

// player movement, run identically by the client (prediction) and the server (authority).
// one call = one fixed tick of TICK_DT; same state + same input + same terrain = same result

PLAYER_SIZE    :: 0.8  // cube edge length in world units (one block = 1)
PLAYER_GRAVITY :: 25.0
PLAYER_JUMP    :: 8.0
PLAYER_STEP    :: 1.0  // highest ledge the player walks up without jumping
PLAYER_SPEED   :: 6.0

PlayerState :: struct {
	position:   [3]f32, // bottom center of the cube
	velocity_y: f32,
	on_ground:  bool,
	facing:     f32, // radians around y, follows the movement direction
	speed:      f32,
}

PlayerInput :: struct {
	seq:  u32,    // increases by one every tick, so the server can say which inputs it has applied
	move: [2]f32, // world-space x/z direction, length 0..1 (the client turns WASD + camera into this)
	jump: bool,
}

// a player standing on the terrain at x, z
player_spawn_state :: proc(t: ^Terrain, x, z: f32) -> PlayerState {
	terrain_ensure_generated(t, int(math.floor(x)), int(math.floor(z)))
	return {position = {x, player_floor(t, x, z), z}, speed = PLAYER_SPEED}
}

player_simulate :: proc(t: ^Terrain, p: ^PlayerState, input: PlayerInput, dt: f32) {
	// wait for the ground to exist instead of falling through it
	if !terrain_loaded(t, int(math.floor(p.position.x)), int(math.floor(p.position.z))) do return

	move := input.move
	if l := linalg.length(move); l > 1 do move /= l // never faster than full speed, whatever the client sends

	if linalg.length(move) > 0.001 {
		p.facing = math.atan2(move.x, move.y)

		// move each axis separately so the cube slides along walls instead of sticking
		step := move * p.speed * dt
		player_try_move(t, p, {step.x, 0, 0})
		player_try_move(t, p, {0, 0, step.y})
	}

	if p.on_ground && input.jump {
		p.velocity_y = PLAYER_JUMP
		p.on_ground = false
	}

	p.velocity_y -= PLAYER_GRAVITY * dt
	p.position.y += p.velocity_y * dt

	floor := player_floor(t, p.position.x, p.position.z)
	p.on_ground = p.position.y <= floor
	if p.on_ground {
		p.position.y = floor
		p.velocity_y = 0
	}
}

player_try_move :: proc(t: ^Terrain, p: ^PlayerState, delta: [3]f32) {
	next := p.position + delta
	if !terrain_loaded(t, int(math.floor(next.x)), int(math.floor(next.z))) do return // edge of the loaded world

	floor := player_floor(t, next.x, next.z)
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
