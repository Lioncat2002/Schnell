package client

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import enet "vendor:ENet"
import "../engine"
import ecs "../odecs/src"
import "../engine/components"
import "game_components"
import "../sim"

// ENet client. until the server's Welcome arrives (or with no server at all) the game runs offline.
// online:
//   - every predicted tick's input goes to the server (player.odin)
//   - snapshots correct the local player: reset to the server's state, then replay the inputs the
//     server hasn't applied yet (reconciliation)
//   - other players are entities drawn INTERP_DELAY_TICKS in the past, blended between snapshots

INTERP_DELAY_TICKS :: 6  // 100 ms at 60 ticks/s: two snapshots of buffer for remote players
MAX_REMOTE_SNAPS   :: 16

NetStatus :: enum { Offline, Connecting, Connected }

RemoteSnap :: struct {
	tick:  u32,
	state: sim.PlayerState,
}

Remote :: struct {
	entity: ecs.EntityID, // Position, Model, Facing, RemotePlayer
	snaps:  [dynamic]RemoteSnap, // oldest first
}

NetClient :: struct {
	host:         ^enet.Host,
	address:      string, // of the current / last connection
	port:         int,
	message:      string, // last connection outcome, shown in the multiplayer panel
	peer:         ^enet.Peer,
	status:       NetStatus,
	welcomed:     bool,
	player_id:    u32,
	name:         string,
	remotes:      map[u32]^Remote,
	remote_model: engine.Model,
	latest_tick:  u32, // newest snapshot
	render_tick:  f64, // the server time remote players are drawn at
}

// sets up ENet; connecting happens later with net_connect (command line or the multiplayer panel)
net_init :: proc(app: ^App) {
	n := &app.net

	mesh := player_cube_mesh({0.2, 0.45, 0.9}, {0.6, 0.85, 1.0}) // other players are blue
	n.remote_model = engine.model_init(mesh.vertices, mesh.indices)
	delete(mesh.vertices)
	delete(mesh.indices)

	if enet.initialize() != 0 {
		n.message = "failed to initialize ENet"
		return
	}
	n.host = enet.host_create(nil, 1, sim.CHANNEL_COUNT, 0, 0)
	if n.host == nil do n.message = "failed to create ENet client"
}

// starts connecting; the game keeps playing offline until the server's Welcome arrives
net_connect :: proc(app: ^App, address: string, port: int, name: string) {
	n := &app.net
	if n.host == nil || n.status != .Offline do return

	addr := enet.Address{port = u16(port)}
	if enet.address_set_host(&addr, strings.clone_to_cstring(address, context.temp_allocator)) != 0 {
		net_set_message(n, fmt.tprintf("couldn't resolve %s", address))
		return
	}
	n.peer = enet.host_connect(n.host, &addr, sim.CHANNEL_COUNT, 0)
	if n.peer == nil {
		net_set_message(n, "couldn't start connecting")
		return
	}

	delete(n.address)
	delete(n.name)
	n.address = strings.clone(address)
	n.port = port
	n.name = strings.clone(name)
	n.status = .Connecting
	net_set_message(n, "")
	fmt.printfln("connecting to %s:%d as %q", address, port, name)
}

// leaves the server (or stops trying to reach it); the game carries on offline
net_disconnect :: proc(app: ^App) {
	n := &app.net
	switch n.status {
	case .Offline:
	case .Connecting:
		enet.peer_reset(n.peer) // nothing to tell the server yet
		net_go_offline(app, "connection cancelled")
	case .Connected:
		enet.peer_disconnect(n.peer, 0) // finishes with a DISCONNECT event in net_update
	}
}

// back to offline play: forget the server's players and any unconfirmed inputs
net_go_offline :: proc(app: ^App, message: string) {
	n := &app.net
	n.status = .Offline
	n.welcomed = false
	n.peer = nil
	n.latest_tick = 0
	clear(&app.local.pending)
	ids := make([dynamic]u32, context.temp_allocator)
	for id in n.remotes do append(&ids, id)
	for id in ids do net_remove_remote(app, id)
	net_set_message(n, message)
	if message != "" do fmt.println(message)
}

net_set_message :: proc(n: ^NetClient, message: string) {
	delete(n.message)
	n.message = strings.clone(message)
}

net_shutdown :: proc(app: ^App) {
	n := &app.net
	if n.host == nil do return
	if n.peer != nil && n.status == .Connected {
		enet.peer_disconnect(n.peer, 0)
		// give the disconnect a moment to reach the server
		event: enet.Event
		for i in 0..<10 {
			if enet.host_service(n.host, &event, 30) > 0 && event.type == .DISCONNECT do break
		}
	}
	enet.host_destroy(n.host)
	enet.deinitialize()
	n.host = nil
}

// welcomed by the server: inputs go to it and its snapshots are the truth
net_online :: proc(app: ^App) -> bool {
	return app.net.welcomed
}

net_update :: proc(app: ^App) {
	n := &app.net
	if n.host == nil do return

	event: enet.Event
	for enet.host_service(n.host, &event, 0) > 0 {
		#partial switch event.type {
		case .CONNECT:
			n.status = .Connected
			hello := sim.HelloMsg{type = .Hello, version = sim.PROTOCOL_VERSION, name = sim.name_to_fixed(n.name)}
			buf: [dynamic]u8
			buf.allocator = context.temp_allocator
			sim.msg_append(&buf, hello)
			net_send(n, sim.CHANNEL_RELIABLE, buf[:], reliable = true)

		case .RECEIVE:
			net_handle_message(app, event.packet.data[:event.packet.dataLength])
			enet.packet_destroy(event.packet)

		case .DISCONNECT:
			net_go_offline(app, n.welcomed ? "disconnected from server" : "couldn't reach server")
		}
	}

	net_update_remotes(app)
}

net_handle_message :: proc(app: ^App, data: []u8) {
	n := &app.net
	type, ok := sim.msg_type(data)
	if !ok do return

	#partial switch type {
	case .Welcome:
		msg := sim.msg_read(data, sim.WelcomeMsg) or_break
		n.player_id = msg.player_id
		n.welcomed = true

		// the server's world: regenerate if our seed differs
		if int(msg.seed) != app.terrain.seed {
			app.seed = i32(msg.seed)
			terrain_reset(app, int(msg.seed))
		}
		app.local.state = sim.state_from_net(msg.state)
		app.local.prev_state = app.local.state
		clear(&app.local.pending)
		fmt.printfln("joined as player %d, seed %d", n.player_id, msg.seed)

	case .Snapshot:
		header := sim.msg_read(data, sim.SnapshotHeader) or_break
		if !n.welcomed || header.tick <= n.latest_tick do return // older than one we already have
		if n.latest_tick == 0 do n.render_tick = f64(header.tick) - INTERP_DELAY_TICKS
		n.latest_tick = header.tick

		seen := make(map[u32]bool, allocator = context.temp_allocator)
		offset := size_of(sim.SnapshotHeader)
		for _ in 0..<header.count {
			sp := sim.msg_read(data, sim.SnapshotPlayer, offset) or_break
			offset += size_of(sim.SnapshotPlayer)
			seen[sp.id] = true
			state := sim.state_from_net(sp.state)
			if sp.id == n.player_id {
				net_reconcile(app, state, header.ack_seq)
			} else {
				net_remote_snapshot(app, sp.id, header.tick, state)
			}
		}

		// players missing from the snapshot have left
		gone := make([dynamic]u32, context.temp_allocator)
		for id in n.remotes {
			if id not_in seen do append(&gone, id)
		}
		for id in gone do net_remove_remote(app, id)
	}
}

// the server's state is the truth as of input ack_seq; redo the inputs it hasn't seen yet on top
net_reconcile :: proc(app: ^App, server_state: sim.PlayerState, ack_seq: u32) {
	l := &app.local
	n := 0
	for n < len(l.pending) && l.pending[n].seq <= ack_seq do n += 1
	remove_range(&l.pending, 0, n)

	l.state = server_state
	for in_ in l.pending {
		sim.terrain_ensure_around(&app.terrain, l.state.position)
		sim.player_simulate(&app.terrain, &l.state, in_, sim.TICK_DT)
	}
}

net_send_inputs :: proc(app: ^App) {
	n := &app.net
	pending := app.local.pending[:]
	count := min(len(pending), sim.INPUTS_PER_PACKET)

	msg := sim.InputMsg{type = .Input, count = u8(count)}
	for in_, i in pending[len(pending) - count:] {
		msg.inputs[i] = sim.input_to_net(in_)
	}
	buf: [dynamic]u8
	buf.allocator = context.temp_allocator
	sim.msg_append(&buf, msg)
	net_send(n, sim.CHANNEL_UNRELIABLE, buf[:], reliable = false)
	enet.host_flush(n.host)
}

net_send :: proc(n: ^NetClient, channel: u8, data: []u8, reliable: bool) {
	if n.peer == nil do return
	flags: enet.PacketFlags = {.RELIABLE} if reliable else {}
	packet := enet.packet_create(raw_data(data), uint(len(data)), flags) // copies data
	enet.peer_send(n.peer, channel, packet)
}

// --- remote players ---

net_remote_snapshot :: proc(app: ^App, id: u32, tick: u32, state: sim.PlayerState) {
	n := &app.net
	r, ok := n.remotes[id]
	if !ok {
		r = new(Remote)
		p := state.position
		r.entity = ecs.add_entity(app.world,
			components.Position{p.x, p.y, p.z},
			components.Model{n.remote_model},
			game_components.Facing{state.facing},
			game_components.RemotePlayer{id},
		)
		n.remotes[id] = r
	}
	if len(r.snaps) >= MAX_REMOTE_SNAPS do ordered_remove(&r.snaps, 0)
	append(&r.snaps, RemoteSnap{tick, state})
}

net_remove_remote :: proc(app: ^App, id: u32) {
	r, ok := app.net.remotes[id]
	if !ok do return
	ecs.remove_entity(app.world, r.entity)
	delete(r.snaps)
	free(r)
	delete_key(&app.net.remotes, id)
}

// draws each remote player at render_tick, blended between the two snapshots around it
net_update_remotes :: proc(app: ^App) {
	n := &app.net
	if len(n.remotes) == 0 do return

	// advance with real time, and drift towards INTERP_DELAY_TICKS behind the newest snapshot
	target := f64(n.latest_tick) - INTERP_DELAY_TICKS
	n.render_tick += f64(app.dt) * sim.TICK_RATE
	if abs(target - n.render_tick) > sim.TICK_RATE do n.render_tick = target // way off (e.g. after a stall)
	n.render_tick += (target - n.render_tick) * 0.1

	for _, r in n.remotes {
		if len(r.snaps) == 0 do continue
		state := r.snaps[len(r.snaps) - 1].state
		position := state.position
		facing := state.facing

		for i in 0..<len(r.snaps) - 1 {
			a, b := r.snaps[i], r.snaps[i + 1]
			if f64(a.tick) <= n.render_tick && n.render_tick <= f64(b.tick) {
				t := f32((n.render_tick - f64(a.tick)) / f64(b.tick - a.tick))
				position = linalg.lerp(a.state.position, b.state.position, t)
				facing = lerp_angle(a.state.facing, b.state.facing, t)
				break
			}
		}
		if f64(r.snaps[0].tick) > n.render_tick {
			position = r.snaps[0].state.position // too new to blend yet
			facing = r.snaps[0].state.facing
		}

		pos := ecs.get_component(app.world, r.entity, components.Position)
		pos^ = {position.x, position.y, position.z}
		ecs.get_component(app.world, r.entity, game_components.Facing).radians = facing
	}
}

// blends between two angles the short way round
lerp_angle :: proc(a, b, t: f32) -> f32 {
	d := math.mod(b - a + 3 * math.PI, 2 * math.PI) - math.PI
	return a + d * t
}
