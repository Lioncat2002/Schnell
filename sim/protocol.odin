package sim

import "core:mem"

// network protocol shared by the game and the server (sent over ENet).
// messages are packed structs copied straight into packets; both ends are the same build, so the
// layout and byte order always match. the first byte of every message is its MsgType.

PROTOCOL_VERSION :: 3 // 2: trees stamped into the chunks, 3: .vox structures stamped into the chunks
DEFAULT_PORT     :: 7777
MAX_PLAYERS      :: 32
NAME_LEN         :: 32

CHANNEL_RELIABLE   :: 0 // hello / welcome
CHANNEL_UNRELIABLE :: 1 // inputs / snapshots: newer data replaces older, so losing one is fine
CHANNEL_COUNT      :: 2

TICK_RATE         :: 60
TICK_DT           :: 1.0 / f32(TICK_RATE)
SNAPSHOT_EVERY    :: 3 // ticks between snapshots (20 per second)
INPUTS_PER_PACKET :: 4 // each input packet repeats the last few inputs, so a lost packet costs nothing

MsgType :: enum u8 {
	Hello = 1, // client -> server: version + name
	Welcome,   // server -> client: your id, the world seed, your starting state
	Input,     // client -> server: the latest inputs
	Snapshot,  // server -> client: every player's state + the last input of yours it applied
}

NetPlayerState :: struct #packed {
	position:   [3]f32,
	velocity_y: f32,
	facing:     f32,
	speed:      f32,
	on_ground:  u8,
}

NetInput :: struct #packed {
	seq:  u32,
	move: [2]f32,
	jump: u8,
}

HelloMsg :: struct #packed {
	type:    MsgType,
	version: u16,
	name:    [NAME_LEN]u8,
}

WelcomeMsg :: struct #packed {
	type:      MsgType,
	player_id: u32,
	seed:      i64,
	state:     NetPlayerState,
}

InputMsg :: struct #packed {
	type:   MsgType,
	count:  u8,
	inputs: [INPUTS_PER_PACKET]NetInput, // oldest first; only the first `count` are used
}

// followed by `count` SnapshotPlayer
SnapshotHeader :: struct #packed {
	type:    MsgType,
	tick:    u32,
	ack_seq: u32, // the last input seq of the receiving player the server has applied
	count:   u16,
}

SnapshotPlayer :: struct #packed {
	id:    u32,
	state: NetPlayerState,
}

state_to_net :: proc(s: PlayerState) -> NetPlayerState {
	return {s.position, s.velocity_y, s.facing, s.speed, u8(s.on_ground)}
}

state_from_net :: proc(n: NetPlayerState) -> PlayerState {
	return {n.position, n.velocity_y, n.on_ground != 0, n.facing, n.speed}
}

input_to_net :: proc(i: PlayerInput) -> NetInput {
	return {i.seq, i.move, u8(i.jump)}
}

input_from_net :: proc(n: NetInput) -> PlayerInput {
	return {n.seq, n.move, n.jump != 0}
}

name_to_fixed :: proc(name: string) -> (out: [NAME_LEN]u8) {
	copy(out[:NAME_LEN - 1], name) // always leaves a zero at the end
	return
}

name_from_fixed :: proc(name: ^[NAME_LEN]u8) -> string {
	n := 0
	for n < NAME_LEN && name[n] != 0 do n += 1
	return string(name[:n])
}

// reads a T at offset, if the data is long enough
msg_read :: proc(data: []u8, $T: typeid, offset := 0) -> (out: T, ok: bool) {
	if offset < 0 || offset + size_of(T) > len(data) do return {}, false
	mem.copy(&out, &data[offset], size_of(T))
	return out, true
}

msg_type :: proc(data: []u8) -> (MsgType, bool) {
	if len(data) == 0 do return {}, false
	return MsgType(data[0]), true
}

// appends the raw bytes of v
msg_append :: proc(buf: ^[dynamic]u8, v: $T) {
	v := v
	append(buf, ..mem.ptr_to_bytes(&v))
}
