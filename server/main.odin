package main

// headless authoritative server. clients send inputs; the server runs them through the same
// sim.player_simulate the client predicts with, and sends everyone's state back as snapshots.
//
//   odin run server -- -port:7777 -seed:57
//   -bind:host  listen only on that address instead of all of them (on Fly.io: -bind:fly-global-services,
//               which is where Fly delivers UDP)

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import enet "vendor:ENet"
import "../sim"

SAVE_FILE           :: "players.json" // last position of each player name
SAVE_EVERY_SECONDS  :: 30
MAX_QUEUED_INPUTS   :: 120 // ~2 seconds; inputs beyond this are dropped
MAX_INPUT_BURST     :: 4   // inputs a client may bank to catch up after a hiccup; on average it gets 1 per tick
KEEP_CHUNKS_RADIUS  :: 3   // chunks further than this from every player are freed
PREFETCH_RADIUS     :: 2   // chunks this close to a player are generated ahead of time on worker threads
SPAWN               :: [2]f32{0.5, 0.5}

Player :: struct {
	id:          u32,
	peer:        ^enet.Peer,
	name:        string,
	welcomed:    bool,
	state:       sim.PlayerState,
	inputs:      [dynamic]sim.PlayerInput, // received, not yet applied
	last_seq:    u32, // last input applied (acked in snapshots)
	input_budget: int, // +1 per tick up to MAX_INPUT_BURST, -1 per input applied: no running faster than real time
	newest_seq:  u32, // last input queued (older repeats are skipped)
}

Server :: struct {
	host:    ^enet.Host,
	terrain: sim.Terrain,
	jobs:    sim.ChunkJobs, // worker threads generating chunks ahead of the players
	players: map[u32]^Player,
	next_id: u32,
	tick:    u32,
	saved:   map[string][3]f32,
}

main :: proc() {
	port := sim.DEFAULT_PORT
	seed := 57
	bind := "" // empty: every address
	for arg in os.args[1:] {
		if strings.has_prefix(arg, "-port:") do port, _ = strconv.parse_int(arg[len("-port:"):])
		if strings.has_prefix(arg, "-seed:") do seed, _ = strconv.parse_int(arg[len("-seed:"):])
		if strings.has_prefix(arg, "-bind:") do bind = arg[len("-bind:"):]
	}

	if enet.initialize() != 0 {
		fmt.eprintln("failed to initialize ENet")
		os.exit(1)
	}
	defer enet.deinitialize()

	s: Server
	s.terrain.seed = seed
	s.next_id = 1

	// trees are stamped into chunks from these templates; clients build the same ones
	sim.tree_templates_init()
	sim.structures_init()
	sim.chunk_jobs_start(&s.jobs)
	defer sim.chunk_jobs_stop(&s.jobs)
	address := enet.Address{host = enet.HOST_ANY, port = u16(port)}
	if bind != "" && enet.address_set_host(&address, strings.clone_to_cstring(bind, context.temp_allocator)) != 0 {
		fmt.eprintfln("couldn't resolve -bind:%s", bind)
		os.exit(1)
	}
	s.host = enet.host_create(&address, sim.MAX_PLAYERS, sim.CHANNEL_COUNT, 0, 0)
	if s.host == nil {
		fmt.eprintfln("failed to listen on %s:%d", bind != "" ? bind : "*", port)
		os.exit(1)
	}
	defer enet.host_destroy(s.host)

	load_saves(&s)
	fmt.printfln("server listening on %s:%d, seed %d", bind != "" ? bind : "*", port, seed)

	tick_duration := time.Second / sim.TICK_RATE
	next_tick := time.tick_now()
	last_save := time.tick_now()

	for {
		// handle network events until the next tick is due
		for {
			remaining := time.tick_diff(time.tick_now(), next_tick)
			if remaining <= 0 do break
			event: enet.Event
			if enet.host_service(s.host, &event, u32(math.ceil(time.duration_milliseconds(remaining)))) <= 0 do continue
			handle_event(&s, event)
		}

		next_tick = time.tick_add(next_tick, tick_duration)
		// after a long stall, start ticking from now instead of running a burst of catch-up ticks
		if time.tick_diff(next_tick, time.tick_now()) > 250 * time.Millisecond do next_tick = time.tick_now()

		server_tick(&s)

		if time.duration_seconds(time.tick_since(last_save)) > SAVE_EVERY_SECONDS {
			for _, p in s.players do remember_player(&s, p)
			write_saves(&s)
			last_save = time.tick_now()
		}
		free_all(context.temp_allocator)
	}
}

handle_event :: proc(s: ^Server, event: enet.Event) {
	#partial switch event.type {
	case .CONNECT:
		p := new(Player)
		p.id = s.next_id
		p.peer = event.peer
		s.next_id += 1
		event.peer.data = rawptr(uintptr(p.id))
		s.players[p.id] = p
		fmt.printfln("player %d connected", p.id)

	case .RECEIVE:
		defer enet.packet_destroy(event.packet)
		p, ok := s.players[u32(uintptr(event.peer.data))]
		if !ok do return
		handle_message(s, p, event.packet.data[:event.packet.dataLength])

	case .DISCONNECT:
		id := u32(uintptr(event.peer.data))
		p, ok := s.players[id]
		if !ok do return
		fmt.printfln("player %d (%s) disconnected", id, p.name)
		if p.welcomed {
			remember_player(s, p)
			write_saves(s)
		}
		delete(p.inputs)
		delete(p.name)
		free(p)
		delete_key(&s.players, id)
	}
}

handle_message :: proc(s: ^Server, p: ^Player, data: []u8) {
	type, ok := sim.msg_type(data)
	if !ok do return

	#partial switch type {
	case .Hello:
		hello := sim.msg_read(data, sim.HelloMsg) or_break
		if hello.version != sim.PROTOCOL_VERSION {
			fmt.printfln("player %d has protocol %d, need %d", p.id, hello.version, sim.PROTOCOL_VERSION)
			enet.peer_disconnect(p.peer, 0)
			return
		}
		p.name = strings.clone(sim.name_from_fixed(&hello.name))

		// back where this name left off, otherwise at the spawn point
		spawn := SPAWN
		if pos, found := s.saved[p.name]; found do spawn = pos.xz
		p.state = sim.player_spawn_state(&s.terrain, spawn.x, spawn.y)
		p.welcomed = true

		welcome := sim.WelcomeMsg{type = .Welcome, player_id = p.id, seed = i64(s.terrain.seed), state = sim.state_to_net(p.state)}
		buf: [dynamic]u8
		buf.allocator = context.temp_allocator
		sim.msg_append(&buf, welcome)
		send(p.peer, sim.CHANNEL_RELIABLE, buf[:], reliable = true)
		fmt.printfln("player %d is %q at (%.1f, %.1f, %.1f)", p.id, p.name, p.state.position.x, p.state.position.y, p.state.position.z)

	case .Input:
		if !p.welcomed do return
		msg := sim.msg_read(data, sim.InputMsg) or_break
		for i in 0..<min(int(msg.count), sim.INPUTS_PER_PACKET) {
			input := sim.input_from_net(msg.inputs[i])
			if input.seq <= p.newest_seq do continue // a repeat of one already queued
			if len(p.inputs) >= MAX_QUEUED_INPUTS do break
			append(&p.inputs, input)
			p.newest_seq = input.seq
		}
	}
}

server_tick :: proc(s: ^Server) {
	s.tick += 1

	// chunks around players are generated in the background before anyone reaches them; movement
	// still generates its 3x3 on the spot if a player outruns the workers
	sim.chunk_jobs_collect(&s.jobs, &s.terrain)
	for _, p in s.players {
		if !p.welcomed do continue
		c := sim.chunk_coord(int(math.floor(p.state.position.x)), int(math.floor(p.state.position.z)))
		for dz in -PREFETCH_RADIUS..=PREFETCH_RADIUS {
			for dx in -PREFETCH_RADIUS..=PREFETCH_RADIUS {
				sim.chunk_jobs_request(&s.jobs, &s.terrain, c + {dx, dz})
			}
		}
	}

	// apply queued inputs; a player only moves when their inputs arrive, so the client's
	// prediction and the server step through exactly the same inputs
	for _, p in s.players {
		if !p.welcomed do continue
		p.input_budget = min(p.input_budget + 1, MAX_INPUT_BURST)
		n := min(len(p.inputs), p.input_budget)
		p.input_budget -= n
		for input in p.inputs[:n] {
			sim.terrain_ensure_around(&s.terrain, p.state.position)
			sim.player_simulate(&s.terrain, &p.state, input, sim.TICK_DT)
			p.last_seq = input.seq
		}
		remove_range(&p.inputs, 0, n)
	}

	if s.tick % sim.SNAPSHOT_EVERY == 0 do send_snapshots(s)
	if s.tick % sim.TICK_RATE == 0 do unload_far_chunks(s)
}

// every player gets everyone's state, with their own last applied input
send_snapshots :: proc(s: ^Server) {
	players: [dynamic]sim.SnapshotPlayer
	players.allocator = context.temp_allocator
	for id, p in s.players {
		if p.welcomed do append(&players, sim.SnapshotPlayer{id = id, state = sim.state_to_net(p.state)})
	}

	for _, p in s.players {
		if !p.welcomed do continue
		buf: [dynamic]u8
		buf.allocator = context.temp_allocator
		sim.msg_append(&buf, sim.SnapshotHeader{type = .Snapshot, tick = s.tick, ack_seq = p.last_seq, count = u16(len(players))})
		for sp in players do sim.msg_append(&buf, sp)
		send(p.peer, sim.CHANNEL_UNRELIABLE, buf[:], reliable = false)
	}
}

unload_far_chunks :: proc(s: ^Server) {
	far := make([dynamic][2]int, context.temp_allocator)
	for coord in s.terrain.chunks {
		near := false
		for _, p in s.players {
			c := sim.chunk_coord(int(math.floor(p.state.position.x)), int(math.floor(p.state.position.z)))
			if max(abs(coord.x - c.x), abs(coord.y - c.y)) <= KEEP_CHUNKS_RADIUS {
				near = true
				break
			}
		}
		if !near do append(&far, coord)
	}
	for coord in far do sim.chunk_free(&s.terrain, coord)
}

send :: proc(peer: ^enet.Peer, channel: u8, data: []u8, reliable: bool) {
	flags: enet.PacketFlags = {.RELIABLE} if reliable else {}
	packet := enet.packet_create(raw_data(data), uint(len(data)), flags) // copies data
	enet.peer_send(peer, channel, packet)
}

// --- saving ---

remember_player :: proc(s: ^Server, p: ^Player) {
	if !p.welcomed do return
	if p.name not_in s.saved do s.saved[strings.clone(p.name)] = {}
	s.saved[p.name] = p.state.position
}

load_saves :: proc(s: ^Server) {
	data, err := os.read_entire_file(SAVE_FILE, context.temp_allocator)
	if err != nil do return // no save yet
	if json.unmarshal(data, &s.saved) != nil {
		fmt.eprintfln("couldn't read %s, starting with no saved players", SAVE_FILE)
	}
}

write_saves :: proc(s: ^Server) {
	data, err := json.marshal(s.saved, {pretty = true}, context.temp_allocator)
	if err != nil do return
	if werr := os.write_entire_file(SAVE_FILE, data); werr != nil {
		fmt.eprintfln("couldn't write %s: %v", SAVE_FILE, werr)
	}
}
