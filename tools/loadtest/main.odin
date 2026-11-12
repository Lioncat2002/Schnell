package main

// load tester: connects N bots to a server; they wander around and jump, running the same
// prediction as the real client. reports once a second and at the end:
//   - how many bots joined. a full server (sim.MAX_PLAYERS) silently ignores further connection
//     attempts, so those bots show up as "no answer"; so does an unreachable server
//   - snapshots per second and the worst gap between snapshots (server tick hitches show up here)
//   - reconciliation corrections: predicted state != server state for an acked input
//   - round-trip time
//
//   odin run tools/loadtest -o:speed -- -bots:100 -seconds:60 -connect:127.0.0.1:7777

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import enet "vendor:ENet"
import "../../sim"

HISTORY       :: 256 // predicted states kept per bot, indexed by seq % HISTORY
KEEP_RADIUS   :: 3   // chunks further than this from every bot are freed

Bot :: struct {
	index:      int,
	peer:       ^enet.Peer,
	connected:  bool,
	welcomed:   bool,
	refused:    bool, // disconnected before being welcomed
	dropped:    bool, // disconnected after being welcomed
	id:         u32,
	state:      sim.PlayerState,
	seq:        u32,
	pending:    [dynamic]sim.PlayerInput,
	history:    [HISTORY]struct { seq: u32, state: sim.PlayerState },

	move:       [2]f32,
	turn_at:    time.Tick, // pick a new direction after this

	snapshots:  int,
	last_snap:  time.Tick,
	worst_gap:  time.Duration,
	corrections: int,
	checked:    int,
}

Totals :: struct {
	joined, refused, dropped, waiting: int,
	snapshots, corrections, checked: int,
	worst_gap: time.Duration,
	rtt_sum, rtt_count: int,
}

main :: proc() {
	address := "127.0.0.1"
	port := sim.DEFAULT_PORT
	bot_count := 50
	seconds := 60
	ramp := 20 // bots connecting per second
	for arg in os.args[1:] {
		switch {
		case strings.has_prefix(arg, "-connect:"):
			host_port := arg[len("-connect:"):]
			if i := strings.last_index_byte(host_port, ':'); i >= 0 {
				address = host_port[:i]
				port, _ = strconv.parse_int(host_port[i + 1:])
			} else {
				address = host_port
			}
		case strings.has_prefix(arg, "-bots:"):    bot_count, _ = strconv.parse_int(arg[len("-bots:"):])
		case strings.has_prefix(arg, "-seconds:"): seconds, _ = strconv.parse_int(arg[len("-seconds:"):])
		case strings.has_prefix(arg, "-ramp:"):    ramp, _ = strconv.parse_int(arg[len("-ramp:"):])
		case:
			fmt.eprintfln("unknown argument %q", arg)
			fmt.eprintln("usage: loadtest [-connect:host:port] [-bots:N] [-seconds:S] [-ramp:bots_per_second]")
			os.exit(1)
		}
	}
	bot_count = max(bot_count, 1)
	ramp = max(ramp, 1)

	sim.tree_templates_init() // bots predict against the same stamped trees and buildings as the server
	sim.structures_init()

	if enet.initialize() != 0 {
		fmt.eprintln("failed to initialize ENet")
		os.exit(1)
	}
	defer enet.deinitialize()

	// one host, one socket, a peer per bot
	host := enet.host_create(nil, uint(bot_count), sim.CHANNEL_COUNT, 0, 0)
	if host == nil {
		fmt.eprintln("failed to create ENet host")
		os.exit(1)
	}
	defer enet.host_destroy(host)

	server_addr := enet.Address{port = u16(port)}
	if enet.address_set_host(&server_addr, strings.clone_to_cstring(address)) != 0 {
		fmt.eprintfln("couldn't resolve %s", address)
		os.exit(1)
	}

	bots := make([]Bot, bot_count)
	for &b, i in bots do b.index = i

	// every bot predicts against one shared copy of the world (same seed for all)
	terrain: sim.Terrain
	terrain.seed = -1

	fmt.printfln("%d bots -> %s:%d for %d s (connecting %d/s)", bot_count, address, port, seconds, ramp)

	start := time.tick_now()
	tick_duration := time.Second / sim.TICK_RATE
	next_tick := start
	next_report := time.tick_add(start, time.Second)
	connected_so_far := 0
	tick := 0

	for time.duration_seconds(time.tick_since(start)) < f64(seconds) {
		// network events until the next tick
		for {
			remaining := time.tick_diff(time.tick_now(), next_tick)
			if remaining <= 0 do break
			event: enet.Event
			if enet.host_service(host, &event, u32(math.ceil(time.duration_milliseconds(remaining)))) <= 0 do continue
			handle_event(bots, &terrain, event)
		}
		next_tick = time.tick_add(next_tick, tick_duration)
		if time.tick_diff(next_tick, time.tick_now()) > 250 * time.Millisecond do next_tick = time.tick_now()
		tick += 1

		// ramp up connections
		want := min(bot_count, int(time.duration_seconds(time.tick_since(start)) * f64(ramp)) + 1)
		for connected_so_far < want {
			b := &bots[connected_so_far]
			b.peer = enet.host_connect(host, &server_addr, sim.CHANNEL_COUNT, 0)
			if b.peer != nil do b.peer.data = rawptr(uintptr(b.index + 1))
			connected_so_far += 1
		}

		for &b in bots {
			if b.welcomed && !b.dropped do bot_step(&b, &terrain)
		}
		enet.host_flush(host)

		if tick % sim.TICK_RATE == 0 do free_far_chunks(&terrain, bots)
		free_all(context.temp_allocator)

		if time.tick_diff(next_report, time.tick_now()) >= 0 {
			next_report = time.tick_add(next_report, time.Second)
			t := totals(bots)
			fmt.printfln("%3.0fs  joined %d  no answer %d  refused %d  dropped %d  snapshots/s per bot %.1f  worst gap %.0f ms  corrections %d/%d  rtt %d ms",
				time.duration_seconds(time.tick_since(start)), t.joined, t.waiting, t.refused, t.dropped,
				f64(t.snapshots) / max(f64(t.joined), 1) / max(time.duration_seconds(time.tick_since(start)), 1),
				time.duration_milliseconds(t.worst_gap), t.corrections, t.checked,
				t.rtt_count > 0 ? t.rtt_sum / t.rtt_count : 0)
		}
	}

	t := totals(bots) // before leaving, while round-trip times are still meaningful

	// leave politely so the server saves and frees the bots
	for &b in bots {
		if b.peer != nil && b.connected && !b.dropped do enet.peer_disconnect(b.peer, 0)
	}
	for _ in 0..<50 {
		event: enet.Event
		if enet.host_service(host, &event, 20) > 0 && event.type == .RECEIVE do enet.packet_destroy(event.packet)
	}

	fmt.println("\n--- summary")
	fmt.printfln("bots joined:         %d of %d", t.joined, bot_count)
	fmt.printfln("no answer:           %d (server full, unreachable, or still connecting)", t.waiting)
	fmt.printfln("refused:             %d (disconnected before joining, e.g. protocol mismatch)", t.refused)
	fmt.printfln("dropped mid-test:    %d", t.dropped)
	fmt.printfln("snapshots received:  %d (server sends %d/s per player)", t.snapshots, sim.TICK_RATE / sim.SNAPSHOT_EVERY)
	fmt.printfln("worst snapshot gap:  %.0f ms (normal is ~%d ms; bigger means server hitches or packet loss)",
		time.duration_milliseconds(t.worst_gap), 1000 / (sim.TICK_RATE / sim.SNAPSHOT_EVERY))
	fmt.printfln("corrections:         %d of %d checked acks (should be ~0: prediction matches the server)", t.corrections, t.checked)
	fmt.printfln("average rtt:         %d ms", t.rtt_count > 0 ? t.rtt_sum / t.rtt_count : 0)
}

handle_event :: proc(bots: []Bot, terrain: ^sim.Terrain, event: enet.Event) {
	index := int(uintptr(event.peer.data)) - 1
	if index < 0 || index >= len(bots) {
		if event.type == .RECEIVE do enet.packet_destroy(event.packet)
		return
	}
	b := &bots[index]

	#partial switch event.type {
	case .CONNECT:
		b.connected = true
		hello := sim.HelloMsg{type = .Hello, version = sim.PROTOCOL_VERSION, name = sim.name_to_fixed(fmt.tprintf("bot%d", b.index))}
		buf: [dynamic]u8
		buf.allocator = context.temp_allocator
		sim.msg_append(&buf, hello)
		send(b.peer, sim.CHANNEL_RELIABLE, buf[:], true)

	case .RECEIVE:
		defer enet.packet_destroy(event.packet)
		handle_message(b, terrain, event.packet.data[:event.packet.dataLength])

	case .DISCONNECT:
		if b.welcomed do b.dropped = true
		else do b.refused = true
		b.connected = false
	}
}

handle_message :: proc(b: ^Bot, terrain: ^sim.Terrain, data: []u8) {
	type, ok := sim.msg_type(data)
	if !ok do return

	#partial switch type {
	case .Welcome:
		w := sim.msg_read(data, sim.WelcomeMsg) or_break
		if terrain.seed != int(w.seed) {
			coords := make([dynamic][2]int, context.temp_allocator)
			for coord in terrain.chunks do append(&coords, coord)
			for coord in coords do sim.chunk_free(terrain, coord)
			terrain.seed = int(w.seed)
		}
		b.welcomed = true
		b.id = w.player_id
		b.state = sim.state_from_net(w.state)
		b.last_snap = time.tick_now()

	case .Snapshot:
		h := sim.msg_read(data, sim.SnapshotHeader) or_break
		now := time.tick_now()
		if b.snapshots > 0 do b.worst_gap = max(b.worst_gap, time.tick_diff(b.last_snap, now))
		b.last_snap = now
		b.snapshots += 1

		offset := size_of(sim.SnapshotHeader)
		for _ in 0..<h.count {
			sp := sim.msg_read(data, sim.SnapshotPlayer, offset) or_break
			offset += size_of(sim.SnapshotPlayer)
			if sp.id != b.id do continue
			reconcile(b, terrain, sim.state_from_net(sp.state), h.ack_seq)
		}
	}
}

// same as the game's net_reconcile, plus counting how often the prediction was wrong
reconcile :: proc(b: ^Bot, terrain: ^sim.Terrain, server_state: sim.PlayerState, ack: u32) {
	if ack > 0 {
		h := b.history[ack % HISTORY]
		if h.seq == ack {
			b.checked += 1
			if h.state != server_state do b.corrections += 1
		}
	}

	n := 0
	for n < len(b.pending) && b.pending[n].seq <= ack do n += 1
	remove_range(&b.pending, 0, n)

	b.state = server_state
	for in_ in b.pending {
		sim.terrain_ensure_around(terrain, b.state.position)
		sim.player_simulate(terrain, &b.state, in_, sim.TICK_DT)
	}
}

// one tick: wander, predict, send the latest inputs (like the real client)
bot_step :: proc(b: ^Bot, terrain: ^sim.Terrain) {
	if time.tick_diff(b.turn_at, time.tick_now()) >= 0 {
		angle := rand.float32() * math.TAU
		b.move = rand.float32() < 0.15 ? {} : {math.cos(angle), math.sin(angle)} // sometimes stand still
		b.turn_at = time.tick_add(time.tick_now(), time.Duration(rand.float32_range(1, 4) * f32(time.Second)))
	}

	b.seq += 1
	in_ := sim.PlayerInput{seq = b.seq, move = b.move, jump = rand.float32() < 0.01}
	sim.terrain_ensure_around(terrain, b.state.position)
	sim.player_simulate(terrain, &b.state, in_, sim.TICK_DT)
	b.history[b.seq % HISTORY] = {b.seq, b.state}

	if len(b.pending) >= 300 do ordered_remove(&b.pending, 0)
	append(&b.pending, in_)

	count := min(len(b.pending), sim.INPUTS_PER_PACKET)
	msg := sim.InputMsg{type = .Input, count = u8(count)}
	for p, i in b.pending[len(b.pending) - count:] do msg.inputs[i] = sim.input_to_net(p)
	buf: [dynamic]u8
	buf.allocator = context.temp_allocator
	sim.msg_append(&buf, msg)
	send(b.peer, sim.CHANNEL_UNRELIABLE, buf[:], false)
}

send :: proc(peer: ^enet.Peer, channel: u8, data: []u8, reliable: bool) {
	flags: enet.PacketFlags = {.RELIABLE} if reliable else {}
	enet.peer_send(peer, channel, enet.packet_create(raw_data(data), uint(len(data)), flags))
}

free_far_chunks :: proc(t: ^sim.Terrain, bots: []Bot) {
	far := make([dynamic][2]int, context.temp_allocator)
	for coord in t.chunks {
		near := false
		for &b in bots {
			if !b.welcomed || b.dropped do continue
			c := sim.chunk_coord(int(math.floor(b.state.position.x)), int(math.floor(b.state.position.z)))
			if max(abs(coord.x - c.x), abs(coord.y - c.y)) <= KEEP_RADIUS {
				near = true
				break
			}
		}
		if !near do append(&far, coord)
	}
	for coord in far do sim.chunk_free(t, coord)
}

totals :: proc(bots: []Bot) -> (t: Totals) {
	for &b in bots {
		if b.welcomed do t.joined += 1
		if b.peer != nil && !b.welcomed && !b.refused do t.waiting += 1
		if b.refused do t.refused += 1
		if b.dropped do t.dropped += 1
		t.snapshots += b.snapshots
		t.corrections += b.corrections
		t.checked += b.checked
		t.worst_gap = max(t.worst_gap, b.worst_gap)
		if b.peer != nil && b.connected {
			t.rtt_sum += int(b.peer.roundTripTime)
			t.rtt_count += 1
		}
	}
	return
}
