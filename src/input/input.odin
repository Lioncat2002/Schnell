package input

import "vendor:glfw"

is_key_down :: proc(window: glfw.WindowHandle, key: i32) -> bool {
    return glfw.GetKey(window, key) == glfw.PRESS
}
is_mouse_down :: proc(window: glfw.WindowHandle, button: i32) -> bool {
    return glfw.GetMouseButton(window, button) == glfw.PRESS
}
