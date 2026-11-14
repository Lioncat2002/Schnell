package engine

import "vendor:glfw"

platform_init :: proc(){
    glfw.Init()
}

platform_shutdown :: proc(){
    glfw.Terminate()
}

platform_poll_events :: proc(){
    glfw.PollEvents()
}