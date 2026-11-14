
package main

import "core:math"
import "core:math/linalg"
import gl "vendor:OpenGL"
import "vendor:glfw"

import "client"
import "engine"

app: client.App

framebuffer_size_callback :: proc "c" (window: glfw.WindowHandle, width, height: i32) {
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
	defer glfw.DestroyWindow(window.handle)
	glfw.MakeContextCurrent(window.handle)
	glfw.SwapInterval(1) // vsync
	// opengl function ptrs
	gl.load_up_to(4, 1, glfw.gl_set_proc_address)
	glfw.MaximizeWindow(window.handle)

	w, h := glfw.GetFramebufferSize(window.handle)
	gl.Viewport(0, 0, w, h)
	gl.Enable(gl.DEPTH_TEST)


	app = client.App {
		width         = f32(w),
		height        = f32(h),
		window_handle = window.handle,
	}

	glfw.SetFramebufferSizeCallback(window.handle, framebuffer_size_callback)

	client.game_init(&app)

	prev_time := glfw.GetTime()

	gl.Enable(gl.CULL_FACE)
	gl.CullFace(gl.BACK)

	for !glfw.WindowShouldClose(window.handle) {
		curr_time := glfw.GetTime()
		dt := f32(curr_time - prev_time)
		prev_time = curr_time

		engine.platform_poll_events()

		app.dt = dt
		client.game_update(&app)




		client.game_draw(&app)


		glfw.SwapBuffers(window.handle)
		free_all(context.temp_allocator) // uniform names etc. are allocated per frame
	}

	client.game_shutdown(&app)
	engine.platform_shutdown()
}
