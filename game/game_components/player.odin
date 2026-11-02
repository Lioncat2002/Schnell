package game_components

// players are drawn rotated to face where they walk; anything with Facing is drawn that way
Facing :: struct {
    radians: f32,
}

// tags the player this game controls; its movement state lives in game.App.local (sim.PlayerState)
LocalPlayer :: struct {}

// another player, as seen in server snapshots
RemotePlayer :: struct {
    id: u32,
}
