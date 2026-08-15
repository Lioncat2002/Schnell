package game

import "core:math/linalg"
import "../src"
import "../src/input"
import "vendor:glfw"

camera_update :: proc(camera: ^src.Camera, dt: f32) {
	speed := camera.speed * dt

	forward := linalg.normalize([3]f32{camera.front.x, 0, camera.front.z})
	right := linalg.normalize(linalg.cross(forward, camera.up))

	if input.is_key_down(camera.window_handle, input.KEY_W) do camera.position += forward * speed
	if input.is_key_down(camera.window_handle, input.KEY_S) do camera.position -= forward * speed
	if input.is_key_down(camera.window_handle, input.KEY_A) do camera.position -= right * speed
	if input.is_key_down(camera.window_handle, input.KEY_D) do camera.position += right * speed
	if input.is_key_down(camera.window_handle, input.KEY_SPACE) do camera.position.y += speed
	if input.is_key_down(camera.window_handle, input.KEY_LEFT_CONTROL) do camera.position.y -= speed
	if input.is_key_down(camera.window_handle, input.KEY_Q) do camera.yaw -= speed * 10
	if input.is_key_down(camera.window_handle, input.KEY_E) do camera.yaw += speed * 10

    src.camera_update_front(camera)
}