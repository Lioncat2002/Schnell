package src

import "core:math"
import "core:math/linalg"
import "vendor:glfw"

Camera :: struct {
	window_handle: glfw.WindowHandle,
	position:      [3]f32,
	target:        [3]f32,
	front:         [3]f32,
	up:            [3]f32,
	yaw:           f32, // degrees
	pitch:         f32,
	fov:           f32,
	aspect:        f32,
	near, far:     f32,
	speed:         f32,
}

camera_init :: proc(aspect: f32, handle: glfw.WindowHandle) -> Camera {
	c := Camera {
		window_handle = handle,
		position      = {256, 100, 256},
		target        = {0, 0, 0},
		up            = {0, 1, 0},
		yaw           = -90,
		pitch         = -45,
		fov           = 60,
		aspect        = aspect,
		near          = 0.1,
		far           = 10000,
		speed         = 5,
	}
	camera_update_front(&c)
	return c
}

camera_update_front :: proc(c: ^Camera) {
	yaw_r := linalg.to_radians(c.yaw)
	pitch_r := linalg.to_radians(c.pitch)
	c.front = linalg.normalize(
		[3]f32 {
			math.cos(yaw_r) * math.cos(pitch_r),
			math.sin(pitch_r),
			math.sin(yaw_r) * math.cos(pitch_r),
		},
	)
}

camera_update :: proc(camera: ^Camera, dt: f32) {
	speed := camera.speed * dt

	forward := linalg.normalize([3]f32{camera.front.x, 0, camera.front.z})
	right := linalg.normalize(linalg.cross(forward, camera.up))

	if is_key_down(camera.window_handle, glfw.KEY_W) do camera.position += forward * speed
	if is_key_down(camera.window_handle, glfw.KEY_S) do camera.position -= forward * speed
	if is_key_down(camera.window_handle, glfw.KEY_A) do camera.position -= right * speed
	if is_key_down(camera.window_handle, glfw.KEY_D) do camera.position += right * speed
	if is_key_down(camera.window_handle, glfw.KEY_SPACE) do camera.position.y += speed
	if is_key_down(camera.window_handle, glfw.KEY_LEFT_CONTROL) do camera.position.y -= speed
	if is_key_down(camera.window_handle, glfw.KEY_Q) do camera.yaw -= speed * 10
	if is_key_down(camera.window_handle, glfw.KEY_E) do camera.yaw += speed * 10
	// if is_key_down(camera.window_handle, glfw.KEY_UP) do camera.pitch +=  speed*10
	// if is_key_down(camera.window_handle, glfw.KEY_DOWN) do camera.pitch -=  speed*10
}

camera_view :: proc(c: Camera) -> matrix[4, 4]f32 {
	return linalg.matrix4_look_at(c.position, c.position + c.front, c.up)
}

camera_projection :: proc(c: Camera) -> matrix[4, 4]f32 {
	return linalg.matrix4_perspective(linalg.to_radians(c.fov), c.aspect, c.near, c.far)
}
