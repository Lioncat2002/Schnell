# Schnell architecture

Schnell is a voxel game written in Odin. It renders with OpenGL, has an ImGui editor overlay, and supports multiplayer through a headless ENet server. The world is infinite, generated from a seed and streamed in chunks.

This document explains what each top-level module is for, how data moves between them, and where to make changes for common features.

## Modules at a glance

```
main.odin            entry point: window, OpenGL context, frame loop → calls into client/
client/                the client: rendering, meshing, input, camera, UI, ECS, networking client
sim/                 shared simulation: world data, generation, player movement, wire protocol
server/              headless authoritative server (its own executable)
tools/loadtest/      bot load tester for the server (its own executable)
engine/                 small engine layer: window, shaders, models, renderer, camera math, input
odecs/               ECS library (git submodule)
odin-imgui/          Dear ImGui bindings (git submodule; build the static library with build.py)
```

### Dependency rules

```
main.odin ──▶ client ──▶ engine
               │   └──▶ odecs, odin-imgui
               └──────▶ sim ◀──── server
```

- **`sim/` must never import OpenGL, GLFW, ImGui, odecs, or `engine/`** (except the pure `engine/noise`). The server builds `sim` without a window, so any graphics import there breaks the server build. You can check this with `odin check sim -no-entry-point`.
- `server/` imports only `sim/` and `vendor:ENet`.
- `engine/` knows nothing about the game. It wraps OpenGL and GLFW.
- `client/` connects everything together.

## `main.odin`

`main.odin` creates the GLFW window and the OpenGL 4.1 context, and sets the depth test and back-face culling. It then runs the frame loop:

```
platform_poll_events → game_update → game_draw → SwapBuffers → free_all(temp_allocator)
```

The temp allocator is cleared every frame, so anything allocated with `context.temp_allocator` is only valid for that frame.

## `engine/`: engine layer

| File | Purpose |
|---|---|
| `window.odin`, `platform.odin` | Creating the GLFW window, polling events, init and shutdown |
| `shader.odin` | Compiling shaders, setting uniforms (`shader_load_uniform_matrix`, `_vec3`, `_float`), cull mode |
| `model.odin` | `Model` (VAO, VBO and EBO handles), `model_init` from a vertex/index list, `model_destroy`, `model_draw` |
| `renderer.odin` | The command queue. `model_draw` only queues a draw; `renderer_flush` / `renderer_end` issue them |
| `camera.odin` | `Camera` struct plus view and projection matrices from position, yaw and pitch |
| `signal.odin` | `Signal(T)`: a small event type with connect and emit |
| `color.odin` | `Color` |
| `input/` | `is_key_down`, `is_mouse_down`, `KEY_*` constants (GLFW codes) |
| `components/` | Shared ECS components: `Position`, `Model` |
| `loaders/vox_loader.odin` | Parses MagicaVoxel `.vox` files (models, palette, materials) |
| `noise/worley.odin` | Worley (cellular) noise, used for biome regions |

**Vertex format:** every mesh is 9 floats per vertex: position (3), normal (3), colour (3). There are no textures. Colour, including baked ambient occlusion, is per vertex.

**Renderer gotcha:** queued draws use whichever shader is current when `renderer_flush` runs. Before you change the shader or GL state (culling, blending) between groups of draws, call `engine.renderer_flush()`.

## `sim/`: shared simulation

The client and the server both run this code. It must stay **deterministic**: the same seed and the same inputs must produce exactly the same results on every machine.

| File | Purpose |
|---|---|
| `voxel_grid.odin` | `BlockID` enum, `VoxelGrid` (a 3D array of blocks), get/set, `voxel_get_floor` / `voxel_get_ground`, surface blocks per biome |
| `biome.odin` | `BiomeType`; `get_biome(x, z, seed)` picks a biome per Worley cell (about 110 blocks across) |
| `terrain.odin` | `fbm_noise_2d`: layered OpenSimplex2 noise used for terrain height |
| `world.odin` | World constants (`CHUNK_SIZE`, `WORLD_HEIGHT`, `WATER_LEVEL`, …), `Chunk`, `Terrain`, block lookup in world coordinates, `chunk_generate`, `chunk_free`, `terrain_ensure_around` |
| `trees.odin` | `TreeType`, the tree shapes (`generate_oak`, …), `tree_templates` (every variant built once from `TREE_SEED`), `stamp_tree`, `tree_type_for_biome` (which tree grows where, and how often) |
| `chunk_jobs.odin` | Worker threads that build chunks in the background (`chunk_jobs_request` / `chunk_jobs_collect`) |
| `voxel_draw.odin` | Voxel drawing helpers `tree_set`, `tree_ball`, `tree_line`, `tree_blob`, used by boulders and the tree shapes |
| `player.odin` | `PlayerState`, `PlayerInput`, `player_simulate` (one fixed tick of movement and collision), `player_spawn_state` |
| `protocol.odin` | Network constants (port, tick rate, channels), message structs, encode/decode helpers |

### World generation (`chunk_generate`)

A chunk covers 32×32 columns and the full world height. Generating one goes through these steps:

1. **Biome heights:** look up the biome for every column of the chunk plus `BIOME_BLEND_PAD` blocks of padding. Each biome gives a `base` and an `amplitude` (from `biome_terrain`). Both are blurred twice (`blur_2d`) so that biome borders become slopes. The padding is wide enough that neighbouring chunks compute identical values along their shared edges.
2. **Columns:** `height = base + amplitude × fbm noise`. The top block comes from `surface_block_for_biome` and the blocks below it from `subsurface_block_for_biome`. Columns lower than `WATER_LEVEL` are filled with water.
3. **Boulders:** a random generator seeded by the chunk (`chunk_rng_seed`) places them. They stay away from chunk edges so they never need to write into a neighbouring chunk.
4. **Trees:** stamped into the blocks from `tree_templates` (`stamp_tree`), after boulders. Like boulders, a whole tree stays inside its chunk. Each stamped tree is also listed in `Chunk.trees` (`TreeSpawn`), so you can tell which tree is which.

Because trees are blocks, they're part of the chunk mesh and collide on both client and server. `tree_templates_init()` must run at startup, before any chunk is generated. The client, the server and the load tester all call it with the same `TREE_SEED`.

`chunk_generate(t, coord)` builds a chunk right away on the calling thread. It's a wrapper around `chunk_build(seed, coord)`, which touches no shared state, so worker threads can run it.

Every random choice uses the chunk-seeded generator. Never use unseeded `rand` in `sim/`, or clients and the server will generate different worlds.

### Player movement (`player_simulate`)

One call advances one tick of `TICK_DT` (1/60 s): horizontal movement with step-up and wall checks, then jumping, gravity and ground snapping. Movement into chunks that haven't been generated yet is blocked. Call `terrain_ensure_around(t, position)` before simulating.

## `client/`: the client

| File | Purpose |
|---|---|
| `app.odin` | `App` (all client state), `game_init`, `game_update`, `game_draw`, `game_shutdown`, command-line arguments |
| `world_gen.odin` | Chunk streaming around the player (`terrain_update`), meshing (`chunk_mesh`), unloading, `terrain_reset` |
| `greedy_mesh.odin` | Greedy mesher with per-vertex ambient occlusion; `block_color` |
| `player.odin` | Local player: fixed-tick prediction, input sampling, drawing entity, `player_cube_mesh` |
| `net_client.odin` | ENet client: connect and disconnect, reconciliation, remote player interpolation |
| `camera.odin` | Orbit camera around the player: right-drag to rotate, wheel or +/- to zoom |
| `editor_ui.odin` | ImGui panels: Stats, Multiplayer, Hierarchy/Inspector (currently disabled) |
| `vox_model.odin` | `vox_mesh_from_data`: turns a `.vox` model into a mesh |
| `tree_manager.odin` | Legacy glTF loader (`load_gltf_mesh`); not currently used |
| `sim_aliases.odin` | Short names for `sim` types (`BlockID`, `VoxelGrid`, `voxel_grid_get`, …) |
| `game_components/` | Game-specific ECS components (see below) |
| `shaders/` | `vertex.glsl` / `fragment.glsl` (lighting and fog), plus the unused outline shaders |

### Frame order (`game_update` / `game_draw`)

```
net_update       receive snapshots → correct the local player, update other players
player_update    fixed 60 Hz ticks: sample input → player_simulate → send input
camera_update    zoom and rotate, follow the player
terrain_update   collect chunks from the workers, request the nearest missing ones, mesh within a 4 ms budget, free far chunks
game_draw        terrain chunks → players → everything else → ImGui
```

### ECS (odecs)

Entities are told apart by **tag components**. Each kind is drawn with its own query, and removed **by ID**, never by a broad query:

| Entity | Components | Created / removed in |
|---|---|---|
| Terrain chunk mesh | `Position`, `Model`, `TerrainChunk{coord}` | `chunk_mesh` / `chunk_unload` |
| Local player | `Position`, `Model`, `Facing`, `LocalPlayer` | `player_init` |
| Remote player | `Position`, `Model`, `Facing`, `RemotePlayer{id}` | `net_remote_snapshot` / `net_remove_remote` |
| Test `.vox` model | `Position`, `Model` | `game_init` |

Draw queries in `game_draw`:
- `{Position, Model, TerrainChunk}` for terrain.
- `{Position, Model, Facing}` for players, drawn rotated.
- `{Position, Model, none(TerrainChunk, Facing)}` for everything else.

`ecs.get_component` returns a pointer into odecs storage, and that storage can move when entities are added. Fetch the pointer again when you need it instead of keeping it.

### Chunk lifecycle on the client

```
chunk_jobs_request   nearest missing chunks are queued for the worker threads (at most MAX_CHUNKS_IN_FLIGHT)
      │  a worker runs chunk_build
      ▼
chunk_jobs_collect   finished chunks (blocks, with trees and boulders) go into app.terrain
      │  all 8 neighbours exist
      ▼
chunk_mesh           greedy mesh of a padded copy → TerrainChunk entity (ChunkRender)
      │  more than load_radius + CHUNK_UNLOAD_MARGIN chunks away
      ▼
chunk_unload         removes the entity by ID, frees the GPU model, then sim.chunk_free
```

The load radius comes from the **Render Distance** slider.

Player movement can't wait for a worker. `terrain_ensure_around` generates the 3×3 around the player on the spot if any of it is missing. If a background copy of the same chunk arrives later, it's dropped. After a seed change, `terrain_reset` cancels the queued requests, and chunks still being built for the old seed are dropped when collected.

### Networking (client side)

- **Prediction:** every tick, the input is applied locally, added to `app.local.pending`, and sent to the server. Each input packet repeats the last 4 inputs, so a lost packet doesn't matter.
- **Reconciliation:** each snapshot includes `ack_seq`. The client resets to the server's state, drops the inputs the server has already applied, and replays the rest. `sim` is deterministic, so this almost never moves the player visibly.
- **Remote players:** drawn `INTERP_DELAY_TICKS` (100 ms) in the past, blended between snapshots.
- **Offline:** without a server, or before its `Welcome` arrives, the prediction simply is the game. The world seed comes from the server once you join.

## `server/`: authoritative server

`server/main.odin` is a separate executable with no window. It:

- runs a fixed 60 Hz loop, and handles ENet events between ticks;
- queues each player's inputs and applies them with `sim.player_simulate`, limited by an **input budget** of one input per tick on average with a burst of up to 4. A client sending inputs faster than real time can't move faster;
- sends a snapshot to every player 20 times a second, containing all players' states and that player's `ack_seq`;
- generates chunks around **every** player on worker threads, `PREFETCH_RADIUS` chunks ahead (movement still generates its 3×3 on the spot if a player outruns the workers), and frees chunks more than `KEEP_CHUNKS_RADIUS` chunks from all of them;
- saves each player name's position to `players.json` (in the folder the server runs from) when a player disconnects and every 30 s. A returning name spawns where it left.

## `tools/loadtest/`: server load tester

`tools/loadtest/main.odin` connects N bots to a server through one ENet host, so it uses a single socket however many bots there are. The bots wander, jump, and run the same prediction and reconciliation as the real client. Once a second and at the end, it reports:

- bots joined, and bots that got **no answer**. A full server (`MAX_PLAYERS`) silently ignores extra connection attempts, so those bots show up here;
- snapshots per second per bot, and the **worst gap** between snapshots. Server tick hitches show up as large gaps;
- **corrections:** acknowledged inputs where the prediction didn't match the server. This should be 0;
- round-trip time.

```sh
odin run tools/loadtest -o:speed -- -bots:100 -seconds:60 -ramp:20 -connect:127.0.0.1:7777
```

Bots save under the names `bot0`, `bot1`, … in the server's `players.json`. Point the tester at a test server, not the one you play on.

## Building and running

```sh
# once: build the ImGui static library, install ENet
cd odin-imgui && python3 build.py && cd ..
brew install enet

odin run server -- -seed:57 -port:7777     # server
odin run . -- -name:alice                  # client (connects to 127.0.0.1:7777 by default)
odin run . -- -connect:host:7777 -name:bob
odin run . -- -offline                     # single player
```

The **Multiplayer** panel in the game can also connect and disconnect. `server.bin`, `Schnell.bin` and `players.json` are generated files; don't commit them.

---

# How to add features

### A new block type
1. Add it to `BlockID` in `sim/voxel_grid.odin`.
2. Give it a colour in `block_color` in `client/greedy_mesh.odin`. Odin's `switch` statements must cover every enum value, so the compiler tells you if you forget.
3. If the player should walk through it the way they wade through water, update `voxel_get_ground` (collision) and `is_occluder` (ambient occlusion).

### A new biome
1. Add it to `BiomeType` in `sim/biome.odin`, and give it a range in the `switch` in `get_biome`.
2. Add a case to each of: `biome_terrain` and `boulder_chance` (`sim/world.odin`), `surface_block_for_biome` and `subsurface_block_for_biome` (`sim/voxel_grid.odin`), and `tree_type_for_biome` (`sim/trees.odin`).
3. Heights blend automatically. Keep `base + amplitude` below `WORLD_HEIGHT - 8`.

### A new tree type
1. Add it to `TreeType` in `sim/trees.odin`, and decide where it grows in `tree_type_for_biome`.
2. Write `generate_<name>` in `sim/trees.odin` using `tree_line`, `tree_blob` and `tree_ball`, and add it to `generate_tree_grid`.
3. Make the grid big enough. A canopy cut off flat at its edge means the grid is too small. The grid's half-width is also how far from a chunk edge the tree must stand, so wider trees leave wider tree-free strips along chunk borders.
4. Tree shapes are part of world generation, so changing them changes the world. Raise `PROTOCOL_VERSION` so clients with different trees can't join.

### Something placed in the world (boulders, structures, …)
- **Made of blocks**, with collision: write it into `c.blocks` inside `sim.chunk_generate`, after the columns are built, using the chunk-seeded random generator. Either keep it inside one chunk, as boulders do, or plan it from the seed first and have each chunk write only its own part.
- **A model**, without collision: add a spawn list to `sim.Chunk`, fill it in `chunk_build`, and create entities for it in `chunk_mesh`. Keep their IDs in `ChunkRender` so `chunk_unload` can remove them.

### A new kind of entity
1. Add a tag or data component in `client/game_components/`.
2. Create entities with `ecs.add_entity(app.world, components.Position{...}, components.Model{...}, YourTag{...})`, and keep their IDs if you'll need to remove them.
3. Give them their own draw query in `game_draw`, or let them fall through to the "everything else" query. If you add a draw query, exclude your tag from the other queries with `ecs.none(...)`.
4. Remove them by ID (`ecs.remove_entity`) when they go away.

### Gameplay that should be networked (combat, block edits, NPCs, …)
1. **Logic** that both sides need goes in `sim/` (pure and deterministic).
2. **A message:** add a `MsgType` value and a `#packed` struct in `sim/protocol.odin`, and raise `PROTOCOL_VERSION` so old clients are rejected. Use the reliable channel for events that must arrive (block edits, chat), and the unreliable one for frequent state that newer data replaces.
3. **Server:** handle it in `handle_message` (`server/main.odin`), check that it's allowed, and apply it. Either broadcast the result or add it to the snapshot.
4. **Client:** send it from the relevant game code with `net_send`, and handle the server's reply in `net_handle_message` (`client/net_client.odin`).
5. To save it, extend the server's save data (`remember_player`, `write_saves`). The world itself never needs saving: it regenerates from the seed, so only save *changes* to it.

### A shader uniform or a new render pass
- Set uniforms after `engine.use_shader` in `game_draw` (`shader_load_uniform_*`).
- For a pass with different GL state, call `engine.renderer_flush()` first, change the state through a `engine/` helper (keep `gl.` calls out of `client/`), queue the draws, flush, then restore the state.

### A UI panel
Write `draw_<name>_panel(app)` in `client/editor_ui.odin` using `im.Begin` / `im.End`, and call it from `ui_draw`. Movement ignores the keyboard while ImGui has focus (`WantCaptureKeyboard`), so text fields are safe to type in.
