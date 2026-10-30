package game_components

TreeType :: enum u8 { Oak, Birch, Pine, Willow, Cactus }

Tree::struct{
    type: TreeType,
    variant: int,
}
