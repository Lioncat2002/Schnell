package client

import im "../odin-imgui"
import "../sim"
import "../engine"
import "../engine/input"
import "core:math"
import "vendor:glfw"

// camera orbiting the player, starting at an isometric angle.
// right mouse drag rotates around the player; the mouse wheel or +/- zoom in and out
ISO_YAW :: 45.0
ISO_PITCH :: -35.264 // classic isometric: atan(1/sqrt(2))

CAMERA_MOUSE_SENSITIVITY :: 0.2 // degrees per pixel dragged
CAMERA_ZOOM_STEP :: 0.1 // fraction of the distance per scroll notch
CAMERA_ZOOM_KEY_SPEED :: 1.5 // with +/- held, distance changes by this factor per second
CAMERA_MIN_DISTANCE :: 3
CAMERA_MAX_DISTANCE :: 60

orbit: struct {
	distance:   f32,
	last_mouse: [2]f64,
	rotating:   bool, // right drag started outside the UI, keep rotating even if the cursor crosses a panel
	follow_y:   f32,
	cursor_locked: bool, // hidden and captured: mouse movement turns the camera. Esc releases it, a click captures it again
}

// locks (hides and captures) or releases the mouse cursor. while locked, ImGui ignores the mouse,
// so the hidden cursor can't click panels
camera_set_cursor_locked :: proc(app: ^App, locked: bool) {
	orbit.cursor_locked = locked
	engine.set_cursor_locked(app.window_handle, locked)

	io := im.GetIO()
	if locked do io.ConfigFlags += {.NoMouse}
	else do io.ConfigFlags -= {.NoMouse}

	// the cursor jumps when the mode changes; start measuring movement from where it is now
	mx, my := glfw.GetCursorPos(app.window_handle)
	orbit.last_mouse = {mx, my}
}

camera_init_isometric :: proc(camera: ^engine.Camera) {
	camera.yaw = ISO_YAW
	camera.pitch = ISO_PITCH
	orbit.distance = 20
}

camera_update :: proc(app: ^App) {
	camera := &app.camera

	io := im.GetIO()

	// zoom by a fraction of the current distance so it feels the same close up and far away.
	// the wheel is always taken, so scrolling over a panel doesn't pile up and zoom later
	wheel := input.take_scroll()
	if !io.WantCaptureMouse {
		orbit.distance *= math.pow(1 - CAMERA_ZOOM_STEP, wheel)
	}
	if !io.WantCaptureKeyboard {
		zoom_in :=
			input.is_key_down(camera.window_handle, input.KEY_EQUAL) ||
			input.is_key_down(camera.window_handle, input.KEY_KP_ADD)
		zoom_out :=
			input.is_key_down(camera.window_handle, input.KEY_MINUS) ||
			input.is_key_down(camera.window_handle, input.KEY_KP_SUBTRACT)
		if zoom_in do orbit.distance /= math.pow(f32(CAMERA_ZOOM_KEY_SPEED), app.dt)
		if zoom_out do orbit.distance *= math.pow(f32(CAMERA_ZOOM_KEY_SPEED), app.dt)
	}
	orbit.distance = clamp(orbit.distance, CAMERA_MIN_DISTANCE, CAMERA_MAX_DISTANCE)

	// Esc releases the cursor; clicking into the game (not on a panel) captures it again
	if orbit.cursor_locked && input.is_key_down(camera.window_handle, input.KEY_ESCAPE) {
		camera_set_cursor_locked(app, false)
	} else if !orbit.cursor_locked && !io.WantCaptureMouse && input.is_mouse_down(camera.window_handle, glfw.MOUSE_BUTTON_LEFT) {
		camera_set_cursor_locked(app, true)
	}

	mx, my := glfw.GetCursorPos(camera.window_handle)
	mouse := [2]f64{mx, my}
	delta := mouse - orbit.last_mouse
	orbit.last_mouse = mouse

	// the camera only turns while the cursor is captured, so moving to a panel doesn't spin it
	if orbit.cursor_locked {
		camera.yaw += f32(delta.x) * CAMERA_MOUSE_SENSITIVITY
		camera.pitch -= f32(delta.y) * CAMERA_MOUSE_SENSITIVITY
	}

	camera.yaw = math.mod(camera.yaw + 360, 360) // keep it in the UI slider's range
	camera.pitch = clamp(camera.pitch, -89, -10)

	engine.camera_update_front(camera)

	// sit behind the player, looking at the middle of the cube
	player_pos := player_render_position(app)
	if app.local.state.on_ground {
		orbit.follow_y = math.lerp(orbit.follow_y, player_pos.y, 1 - math.exp(-5 * app.dt))
	}
	target := [3]f32{player_pos.x, orbit.follow_y + PLAYER_SIZE * 0.5, player_pos.z}
	//target := app.player.position + {0, PLAYER_SIZE * 0.5, 0}
	camera.position = target - camera.front * orbit.distance

	// keep the camera above the ground
	/*ground := f32(
		sim.terrain_get_floor(
			&app.terrain,
			int(math.floor(camera.position.x)),
			int(math.floor(camera.position.z)),
		),
	)*/
	camera.position.y = max(camera.position.y, 0.3)
}
