import CoreGraphics

/// Deciding which windows are already snapped, so they can be adopted as
/// tiled at start. Kept apart from the windows themselves so it can be tested.
///
/// A window is "on" a zone when all four of its edges are within a tolerance
/// of that zone's edges: a window merely inside a zone (smaller or shifted)
/// does not count. When windows contest a zone the closest one takes it, and
/// equal distances go to the lower window ID, so the result is deterministic.
enum ZoneAdoption {
    struct Window {
        let id: CGWindowID
        let frame: CGRect
        let screenID: CGDirectDisplayID
        /// The landing zones on this window's screen.
        let zones: [CGRect]
    }

    struct Assignment: Equatable {
        let id: CGWindowID
        let screenID: CGDirectDisplayID
        let frame: CGRect
    }

    /// The zone `frame` is on, if any, with its edge distance.
    static func zone(for frame: CGRect, zones: [CGRect],
                     tolerance: CGFloat) -> (zone: CGRect, distance: CGFloat)? {
        var best: (zone: CGRect, distance: CGFloat)?
        for zone in zones {
            let distance = edgeDistance(frame, zone)
            guard distance <= tolerance else { continue }
            if best == nil || distance < best!.distance { best = (zone, distance) }
        }
        return best
    }

    /// The largest difference between corresponding edges of two frames.
    static func edgeDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.minX - b.minX), abs(a.minY - b.minY),
            abs(a.maxX - b.maxX), abs(a.maxY - b.maxY))
    }

    /// Assign each contested zone to a single window, closest first.
    /// Assignments are in the order the windows are adopted. `occupied` holds
    /// the frames already managed on each screen: a zone that overlaps one of
    /// them is taken, so a free window sitting near a restored tile is not
    /// adopted on top of it.
    static func assign(_ windows: [Window], tolerance: CGFloat,
                       occupied: [CGDirectDisplayID: [CGRect]] = [:]) -> [Assignment] {
        struct Candidate {
            let window: Window
            let zone: CGRect
            let distance: CGFloat
        }
        var candidates: [Candidate] = []
        for window in windows {
            guard let match = zone(for: window.frame, zones: window.zones, tolerance: tolerance) else {
                continue
            }
            candidates.append(Candidate(window: window, zone: match.zone, distance: match.distance))
        }
        candidates.sort {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return $0.window.id < $1.window.id
        }
        var claimed: [CGDirectDisplayID: [CGRect]] = [:]
        var assignments: [Assignment] = []
        for candidate in candidates {
            let taken = (occupied[candidate.window.screenID] ?? [])
                + (claimed[candidate.window.screenID] ?? [])
            guard !taken.contains(where: {
                $0.intersects(candidate.zone.insetBy(dx: 0.5, dy: 0.5))
            }) else { continue }
            claimed[candidate.window.screenID, default: []].append(candidate.zone)
            assignments.append(Assignment(id: candidate.window.id,
                                          screenID: candidate.window.screenID,
                                          frame: candidate.zone))
        }
        return assignments
    }
}
