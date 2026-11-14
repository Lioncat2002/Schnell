package engine

import "base:runtime"
import "vendor:glfw"

Window :: struct {
    handle: glfw.WindowHandle,
    width: u64,
    height: u64,
}

create_window :: proc(width: u64, height: u64, title: cstring) -> ^Window {
    glfw.WindowHint(glfw.CONTEXT_VERSION_MAJOR, 4)
    glfw.WindowHint(glfw.CONTEXT_VERSION_MINOR, 1)
    glfw.WindowHint(glfw.OPENGL_PROFILE, glfw.OPENGL_CORE_PROFILE)

    window := glfw.CreateWindow(i32(width), i32(height), title, nil, nil)
    assert(window != nil)
    w := new(Window)
    w.handle = window
    w.width = width
    w.height = height
    return w
}

// hides the cursor and keeps it in the window, reporting unlimited mouse movement (for mouse-look);
// unlocked, the cursor is normal again
set_cursor_locked :: proc(window: ^Window, locked: bool) {
    glfw.SetInputMode(window.handle, glfw.CURSOR, locked ? glfw.CURSOR_DISABLED : glfw.CURSOR_NORMAL)
    // raw motion skips the OS mouse acceleration while locked, where supported
    if glfw.RawMouseMotionSupported() do glfw.SetInputMode(window.handle, glfw.RAW_MOUSE_MOTION, locked ? 1 : 0)
}

// cursor position in window pixels
get_cursor_pos :: proc(window: ^Window) -> [2]f64 {
    x, y := glfw.GetCursorPos(window.handle)
    return {x, y}
}

// makes the window's OpenGL context current on this thread and sets vsync
window_make_current :: proc(window: ^Window, vsync: bool = true) {
    glfw.MakeContextCurrent(window.handle)
    glfw.SwapInterval(vsync ? 1 : 0)
}

window_maximize :: proc(window: ^Window) {
    glfw.MaximizeWindow(window.handle)
}

// size of the drawable area in pixels (larger than the window size on high-DPI screens)
window_framebuffer_size :: proc(window: ^Window) -> (width, height: i32) {
    return glfw.GetFramebufferSize(window.handle)
}

window_should_close :: proc(window: ^Window) -> bool {
    return bool(glfw.WindowShouldClose(window.handle))
}

window_swap_buffers :: proc(window: ^Window) {
    glfw.SwapBuffers(window.handle)
}

// time since the platform started, in seconds
get_time :: proc() -> f64 {
    return glfw.GetTime()
}

// called with the new framebuffer size whenever the window is resized
WindowResizeProc :: #type proc(window: ^Window, width, height: i32)

@(private) resize_window: ^Window
@(private) resize_proc:   WindowResizeProc

window_set_resize_callback :: proc(window: ^Window, callback: WindowResizeProc) {
    resize_window = window
    resize_proc = callback
    glfw.SetFramebufferSizeCallback(window.handle, framebuffer_size_callback)
}

@(private)
framebuffer_size_callback :: proc "c" (handle: glfw.WindowHandle, width, height: i32) {
    context = runtime.default_context()
    if resize_window == nil || resize_proc == nil do return
    resize_window.width = u64(max(width, 0))
    resize_window.height = u64(max(height, 0))
    resize_proc(resize_window, width, height)
}

destroy_window :: proc(window: ^Window){
    glfw.DestroyWindow(window.handle)
    free(window)
}
