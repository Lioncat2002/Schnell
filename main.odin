
package main

import "core:math"
import "core:math/linalg"
import gl "vendor:OpenGL"

import "client"
import "engine"

app: client.App

on_window_resize :: proc(window: ^engine.Window, width, height: i32) {
    gl.Viewport(0, 0, width, height)
    app.width = f32(width)
    app.height = f32(height)
    if height > 0 { // guard against divide-by-zero if window is minimized (height == 0)
        app.camera.aspect = f32(width) / f32(height)
    }
}

main :: proc() {
	engine.platform_init()

	window := engine.create_window(800, 600, "Odin OpenGL Window")
	assert(window != nil)
	defer engine.destroy_window(window)
	engine.window_make_current(window) // vsync on
	engine.renderer_init() // opengl function ptrs
	engine.window_maximize(window)

	w, h := engine.window_framebuffer_size(window)
	gl.Viewport(0, 0, w, h)
	gl.Enable(gl.DEPTH_TEST)


	app = client.App {
		width         = f32(w),
		height        = f32(h),
		window        = window^,
	}

	engine.window_set_resize_callback(window, on_window_resize)

	client.game_init(&app)

	prev_time := engine.get_time()

	gl.Enable(gl.CULL_FACE)
	gl.CullFace(gl.BACK)

	for !engine.window_should_close(window) {
		curr_time := engine.get_time()
		dt := f32(curr_time - prev_time)
		prev_time = curr_time

		engine.platform_poll_events()

		app.dt = dt
		client.game_update(&app)

		client.game_draw(&app)


		engine.window_swap_buffers(window)
		free_all(context.temp_allocator) // uniform names etc. are allocated per frame
	}

	client.game_shutdown(&app)
	engine.platform_shutdown()
}
