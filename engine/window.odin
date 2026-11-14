package engine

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
set_cursor_locked :: proc(window: glfw.WindowHandle, locked: bool) {
    glfw.SetInputMode(window, glfw.CURSOR, locked ? glfw.CURSOR_DISABLED : glfw.CURSOR_NORMAL)
    // raw motion skips the OS mouse acceleration while locked, where supported
    if glfw.RawMouseMotionSupported() do glfw.SetInputMode(window, glfw.RAW_MOUSE_MOTION, locked ? 1 : 0)
}
