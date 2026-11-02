package game_components

// marks the player entity and holds its movement state; the position lives in components.Position
Player :: struct {
    velocity_y: f32,
    on_ground:  bool,
    facing:     f32, // radians around y, follows the movement direction
    speed:      f32,
}
