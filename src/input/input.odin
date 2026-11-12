package input

import "vendor:glfw"

is_key_down :: proc(window: glfw.WindowHandle, key: i32) -> bool {
    return glfw.GetKey(window, key) == glfw.PRESS
}
is_mouse_down :: proc(window: glfw.WindowHandle, button: i32) -> bool {
    return glfw.GetMouseButton(window, button) == glfw.PRESS
}

// mouse wheel, collected from GLFW scroll events. (ImGui's io.MouseWheel can't be used for this: ImGui only
// sets it inside its own frame and clears it at the end, so game code between frames always sees 0)
@(private) scroll_y:    f64
@(private) prev_scroll: glfw.ScrollProc

// call after ImGui's GLFW backend is initialised: ImGui's own scroll callback is kept and still called
install_scroll_callback :: proc(window: glfw.WindowHandle) {
    prev_scroll = glfw.SetScrollCallback(window, scroll_callback)
}

@(private)
scroll_callback :: proc "c" (window: glfw.WindowHandle, x, y: f64) {
    scroll_y += y
    if prev_scroll != nil do prev_scroll(window, x, y)
}

// wheel movement since the last call, in notches (positive = scrolled up / away from you)
take_scroll :: proc() -> f32 {
    s := scroll_y
    scroll_y = 0
    return f32(s)
}
