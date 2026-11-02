package game
import "../src"
import im "../odin-imgui"
import "../odin-imgui/imgui_impl_glfw"
import "../odin-imgui/imgui_impl_opengl3"
import "../src/components"
import ecs "../odecs/src"
import "core:fmt"
import "../sim"

ui_state: struct {
    selected_entity: ecs.EntityID, // or whatever your ECS's handle type is
    has_selection: bool,

    // multiplayer panel fields
    mp_host: [64]u8,
    mp_port: i32,
    mp_name: [sim.NAME_LEN]u8,
}

// fills the multiplayer panel's fields (from the command line, or the defaults)
ui_multiplayer_defaults :: proc(host: string, port: int, name: string) {
    copy(ui_state.mp_host[:len(ui_state.mp_host) - 1], host)
    copy(ui_state.mp_name[:len(ui_state.mp_name) - 1], name)
    ui_state.mp_port = i32(port)
}

draw_multiplayer_panel :: proc(app: ^App) {
    im.Begin("Multiplayer")
    defer im.End()

    n := &app.net
    switch n.status {
    case .Offline:
        im.Text("Offline")
        im.InputText("Host", cstring(&ui_state.mp_host[0]), len(ui_state.mp_host))
        im.InputInt("Port", &ui_state.mp_port, 0)
        im.InputText("Name", cstring(&ui_state.mp_name[0]), len(ui_state.mp_name))
        ui_state.mp_port = clamp(ui_state.mp_port, 1, 65535)

        host := string(cstring(&ui_state.mp_host[0]))
        name := string(cstring(&ui_state.mp_name[0]))
        im.BeginDisabled(host == "" || name == "" || n.host == nil)
        if im.Button("Connect") do net_connect(app, host, int(ui_state.mp_port), name)
        im.EndDisabled()

    case .Connecting:
        im.Text("Connecting to %s:%d...", fmt.ctprint(n.address), i32(n.port))
        if im.Button("Cancel") do net_disconnect(app)

    case .Connected:
        if n.welcomed {
            im.Text("Connected to %s:%d as %s (player %d)", fmt.ctprint(n.address), i32(n.port), fmt.ctprint(n.name), n.player_id)
            im.Text("%d other players, ping %d ms", i32(len(n.remotes)), n.peer.roundTripTime)
        } else {
            im.Text("Joining %s:%d...", fmt.ctprint(n.address), i32(n.port))
        }
        if im.Button("Disconnect") do net_disconnect(app)
    }

    if n.message != "" do im.TextDisabled("%s", fmt.ctprint(n.message))
}

ui_init::proc(){
    im.CHECKVERSION()
	im.CreateContext()
	io := im.GetIO()
	io.ConfigFlags += {.NavEnableKeyboard, .NavEnableGamepad}
	io.ConfigFlags += {.DockingEnable}
}

ui_update::proc(){

}

draw_hierarchy_panel :: proc(app: ^App) {
    im.Begin("Hierarchy")
    defer im.End()

    for arch in ecs.query(app.world, {components.Position}) {
        //entities := ecs.get_table(app.world, arch,{}) // however your ECS exposes entity IDs per archetype
        for i in 0..<len(arch.entities) {
            e := arch.entities[i]
            label := fmt.ctprintf("Entity %d", e)
            is_selected := ui_state.has_selection && ui_state.selected_entity == e
            if im.Selectable(label, is_selected) {
                ui_state.selected_entity = e
                ui_state.has_selection = true
            }
        }
    }
}

draw_inspector_panel :: proc(app: ^App) {
    im.Begin("Inspector")
    defer im.End()

    if !ui_state.has_selection {
        im.Text("No entity selected")
        return
    }

    target := ui_state.selected_entity

    for arch in ecs.query(app.world, {components.Position}) {
        for i in 0..<len(arch.entities) {
            if arch.entities[i] != target do continue

            im.Text("Entity %d", target)
            im.Separator()

            positions := ecs.get_table(app.world, arch, components.Position)
            v := [3]f32{positions[i].x, positions[i].y, positions[i].z}
            if im.DragFloat3("Position", &v, 0.1) {
                positions[i].x = v.x
                positions[i].y = v.y
                positions[i].z = v.z
            }

            return // found and drawn, stop searching other archetypes
        }
    }
}
draw_stats_panel :: proc(app: ^App) {
    im.Begin("Stats")
    defer im.End()

    im.Text("FPS: %.1f", 1.0 / app.dt)
    im.Text("Camera pos: (%.1f, %.1f, %.1f)", app.camera.position.x, app.camera.position.y, app.camera.position.z)
	for arch in ecs.query(app.world, {components.Position}){
		im.Text("Entity count: %d", len(arch.entities))
	}

    n := &app.net
    switch n.status {
    case .Offline:    im.Text("Network: offline")
    case .Connecting: im.Text("Network: connecting...")
    case .Connected:
        rtt := n.peer != nil ? n.peer.roundTripTime : 0
        im.Text("Network: player %d, %d others, ping %d ms, %d inputs unconfirmed", n.player_id, len(n.remotes), rtt, len(app.local.pending))
    }

    player_pos := player_position(app)
    im.Text("Player pos: (%.1f, %.1f, %.1f)", player_pos.x, player_pos.y, player_pos.z)
    // online, the server decides speed and the world seed
    im.BeginDisabled(net_online(app))
    im.SliderFloat("Player Speed", &app.local.state.speed, 0.1, 20.0)
    im.SliderFloat("Camera Distance", &orbit.distance, CAMERA_MIN_DISTANCE, CAMERA_MAX_DISTANCE)
    im.SliderFloat("Camera Yaw", &app.camera.yaw, 0, 360)
    im.SliderFloat("Camera Pitch", &app.camera.pitch, -89, -10)
    if im.Button("Reset Angle") {
        app.camera.yaw = ISO_YAW
        app.camera.pitch = ISO_PITCH
    }
    im.SliderFloat("Render Distance", &app.render_distance, 32, 400)
    im.Text("Chunks loaded: %d", len(app.terrain.chunks))
    prev_seed := app.seed
    im.SliderInt("Seed", &app.seed, 0, 1000)

    if prev_seed != app.seed {
        src.signal_emit(&app.noise_switch_event, NoiseSwitchEvent{"Noise switch button clicked!", app})
    }

    im.EndDisabled()

    // regenerates the tree shapes, then re-places them
    if im.SliderInt("Tree Seed", &app.tree_seed, 0, 1000) {
        tree_models_init(u64(app.tree_seed))
        src.signal_emit(&app.noise_switch_event, NoiseSwitchEvent{"Tree seed changed!", app})
    }

}



ui_draw::proc(app: ^App){
    imgui_impl_opengl3.NewFrame()
	imgui_impl_glfw.NewFrame()
	im.NewFrame()
    im.DockSpaceOverViewport(0, im.GetMainViewport(),{.PassthruCentralNode})

	//im.Begin("Inspector", nil, {.AlwaysAutoResize})
	//im.SliderFloat("Camera Speed", &app.camera.speed, 0.1, 20.0)
	//draw_hierarchy_panel(app)
	//draw_inspector_panel(app)
	draw_stats_panel(app)
	draw_multiplayer_panel(app)

	im.Render()
	imgui_impl_opengl3.RenderDrawData(im.GetDrawData())
}