package sim

import "core:math"
import "core:math/linalg"

// player movement, run identically by the client (prediction) and the server (authority).
// one call = one fixed tick of TICK_DT; same state + same input + same terrain = same result

PLAYER_SIZE    :: 0.8  // cube edge length in world units (one block = 1)
PLAYER_GRAVITY :: 25.0
PLAYER_JUMP    :: 12.0
PLAYER_STEP    :: 1.0  // highest ledge the player walks up without jumping
PLAYER_SPEED   :: 6.0
PLAYER_HEIGHT :: 0.9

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
	return {position = {x, player_floor(t, x, WORLD_HEIGHT, z), z}, speed = PLAYER_SPEED}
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
	new_y := p.position.y + p.velocity_y * dt
	if p.velocity_y >0{
		if player_box_blocked(t, {p.position.x,new_y,p.position.z}){
			new_y = math.floor(new_y + PLAYER_HEIGHT) - PLAYER_HEIGHT // just under the block
			p.velocity_y = 0
		}
	}
	p.position.y = new_y
	//p.position.y += p.velocity_y * dt

	floor := player_floor(t, p.position.x,p.position.y, p.position.z)
	p.on_ground = p.position.y <= floor
	if p.on_ground {
		p.position.y = floor
		p.velocity_y = 0
	}
}

player_try_move :: proc(t: ^Terrain, p: ^PlayerState, delta: [3]f32) {
	next := p.position + delta
	if !terrain_loaded(t, int(math.floor(next.x)), int(math.floor(next.z))) do return // edge of the loaded world
if !player_box_blocked(t, next) {
		p.position = next // free space, including under a canopy
		return
	}
	// blocked at foot level: try stepping up, only when on the ground
	if !p.on_ground do return
	up := next + {0, PLAYER_STEP, 0}
	if player_box_blocked(t, up) do return // a real wall, or no head room
	p.position = next
	p.position.y = player_floor(t, next.x, up.y, next.z)
}

// highest terrain surface under any corner of the cube
player_floor :: proc(t: ^Terrain, x,y, z: f32) -> f32 {
	h :: PLAYER_SIZE * 0.5 - 0.01
		start := int(math.floor(y + 0.01))

	floor := 0
	for corner in ([4][2]f32{{-h, -h}, {h, -h}, {-h, h}, {h, h}}) {
		bx := int(math.floor(x + corner.x))
		bz := int(math.floor(z + corner.y))
		for by := start; by >= 0; by -= 1 {
			if is_blocking(t, bx, by, bz) {
				floor = max(floor, by + 1)
				break
			}
		}
		//floor = max(floor, terrain_get_ground(t, bx, bz))
	}
	return f32(floor)
}

player_box_blocked :: proc(t: ^Terrain, pos: [3]f32)->bool{
	h::PLAYER_SIZE*0.5-0.01
	x0, x1 := int(math.floor(pos.x - h)), int(math.floor(pos.x + h))
	z0, z1 := int(math.floor(pos.z - h)), int(math.floor(pos.z + h))
	y0, y1 := int(math.floor(pos.y + 0.01)), int(math.floor(pos.y + PLAYER_HEIGHT - 0.01))
	for x in x0..=x1 do for z in z0..=z1 do for y in y0..=y1 {
		if is_blocking(t, x, y, z) do return true
	}
	return false
}

// blocks the player can't be inside; water and air are passable
is_blocking :: proc(t: ^Terrain, x, y, z: int) -> bool {
	b := terrain_get(t, x, y, z)
	return b != .Air && b != .Water
}