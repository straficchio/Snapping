import CoreGraphics

/// Decides what happens to the window already at the centre when another
/// window is brought there. Kept apart from the windows so it can be tested.
enum CenterEviction {
    enum Action: Equatable {
        /// The old centre had a tile and it is free: go back to it.
        case restoreToTile(CGRect)
        /// It had no free tile: take the new window's old place.
        case swapIntoTargetPlace
        /// No tile and no swap (the new window was free): go back to its own
        /// pre-centering frame.
        case freeAt(CGRect)
    }

    /// - Parameters:
    ///   - old: the window currently centred.
    ///   - targetWasTiled: whether the window becoming centred was tiled.
    ///   - canSwap: false once another old centre has taken the target's place.
    ///   - occupiedTiles: tiled frames currently in the layout.
    static func action(for old: SnapEntry,
                       targetWasTiled: Bool,
                       canSwap: Bool,
                       occupiedTiles: [CGRect],
                       tolerance: CGFloat = 2) -> Action {
        if old.centeredFromTiled {
            if let tile = old.centeredFrom,
               !occupiedTiles.contains(where: { ZoneAdoption.edgeDistance($0, tile) <= tolerance }) {
                return .restoreToTile(tile)
            }
            // Its tile is gone or taken. It may take the new window's place;
            // otherwise fall back to its own pre-snap frame, never the tile.
            if targetWasTiled, canSwap { return .swapIntoTargetPlace }
            return .freeAt(old.originalFrame)
        }
        // Centered from a free window: no original tile.
        if targetWasTiled, canSwap { return .swapIntoTargetPlace }
        return .freeAt(old.centeredFrom ?? old.originalFrame)
    }
}
