package game

import "core:math"
import "../src"
import "../src/input"
import im "../odin-imgui"
import "vendor:glfw"

// camera orbiting the player, starting at an isometric angle.
// right mouse drag rotates around the player, the mouse wheel moves closer or further away
ISO_YAW   :: 45.0
ISO_PITCH :: -35.264 // classic isometric: atan(1/sqrt(2))

CAMERA_MOUSE_SENSITIVITY :: 0.2 // degrees per pixel dragged

orbit: struct {
	distance:   f32,
	last_mouse: [2]f64,
	rotating:   bool, // right drag started outside the UI, keep rotating even if the cursor crosses a panel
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

	mx, my := glfw.GetCursorPos(camera.window_handle)
	mouse := [2]f64{mx, my}
	delta := mouse - orbit.last_mouse
	orbit.last_mouse = mouse

	right_down := input.is_mouse_down(camera.window_handle, glfw.MOUSE_BUTTON_RIGHT)
	if !right_down {
		orbit.rotating = false
	} else if !orbit.rotating && !io.WantCaptureMouse {
		orbit.rotating = true
		delta = {} // no jump from wherever the cursor was last frame
	}
	if orbit.rotating {
		camera.yaw += f32(delta.x) * CAMERA_MOUSE_SENSITIVITY
		camera.pitch -= f32(delta.y) * CAMERA_MOUSE_SENSITIVITY
	}
	camera.yaw = math.mod(camera.yaw + 360, 360) // keep it in the UI slider's range
	camera.pitch = clamp(camera.pitch, -89, -10)

	src.camera_update_front(camera)

	// sit behind the player, looking at the middle of the cube
	target := app.player.position + {0, PLAYER_SIZE * 0.5, 0}
	camera.position = target - camera.front * orbit.distance

	// keep the camera above the ground
	ground := f32(terrain_get_floor(&app.terrain, int(math.floor(camera.position.x)), int(math.floor(camera.position.z))))
	camera.position.y = max(camera.position.y, ground + 0.3)
}
