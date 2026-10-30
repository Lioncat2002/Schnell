package game

import "core:math"
import "../src"
import im "../odin-imgui"

// isometric-angle camera following the player. the angle is fixed for players (only editable from
// the Stats panel); the mouse wheel moves the camera closer or further away
ISO_YAW   :: 45.0
ISO_PITCH :: -35.264 // classic isometric: atan(1/sqrt(2))

orbit: struct {
	distance: f32,
}

camera_init_isometric :: proc(camera: ^src.Camera) {
	camera.yaw = ISO_YAW
	camera.pitch = ISO_PITCH
	orbit.distance = 20
}

camera_update :: proc(app: ^App) {
	camera := &app.camera

	io := im.GetIO()
	if !io.WantCaptureMouse {
		orbit.distance = clamp(orbit.distance - io.MouseWheel, 3, 60)
	}

	src.camera_update_front(camera)

	// sit behind the player, looking at the middle of the cube
	target := app.player.position + {0, PLAYER_SIZE * 0.5, 0}
	camera.position = target - camera.front * orbit.distance

	// keep the camera above the ground
	ground := f32(voxel_get_floor(app.grid, int(math.floor(camera.position.x)), int(math.floor(camera.position.z))))
	camera.position.y = max(camera.position.y, ground + 0.3)
}
