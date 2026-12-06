import CoreGraphics

/// Snap All: which window takes which zone. Kept apart from the windows
/// themselves so the assignment can be tested.
enum SnapAllPlanner {
    struct Window {
        let id: CGWindowID
        let frame: CGRect
        let screenID: CGDirectDisplayID
        let work: CGRect   // the screen's visible frame inset by the gap
    }

    struct Assignment: Equatable {
        let id: CGWindowID
        let frame: CGRect
    }

    /// Assign every window to the closest free landing zone on its screen
    /// (best-matching windows pick first). The zones already claimed by better
    /// matches also produce void zones, so a window can fill the centre between
    /// two tiles. Windows with no zone left, or only a zone they do not
    /// overlap, are not in the result. Assignments are in the order they were
    /// made.
    static func assign(_ windows: [Window], gap: CGFloat, settings: Settings) -> [Assignment] {
        struct Job {
            let window: Window
            var zones: [CGRect]
            var quality: CGFloat
        }

        var jobs: [Job] = []
        for window in windows {
            let zones = Zones.gridZones(work: window.work, gap: gap)
            guard let quality = zones.map({ overlapQuality($0, window.frame) }).max() else { continue }
            jobs.append(Job(window: window, zones: zones, quality: quality))
        }

        // A lone window on a screen may also take the whole screen, but only
        // if it is already larger than the widest grid zone (2/3 normally,
        // 3/4 on a large display), so "snap all" on a normal-sized window
        // still tiles it.
        let perScreen = Dictionary(grouping: jobs, by: { $0.window.screenID })
        for index in jobs.indices {
            let job = jobs[index]
            guard perScreen[job.window.screenID]?.count == 1 else { continue }
            let widest = job.window.work.width
                * Zones.widestWidthFraction(work: job.window.work) - gap / 2
            let widestArea = widest * job.window.work.height
            guard job.window.frame.width * job.window.frame.height > widestArea else { continue }
            jobs[index].zones.append(job.window.work)
            jobs[index].quality = jobs[index].zones.map { overlapQuality($0, job.window.frame) }.max() ?? jobs[index].quality
        }

        // Best matches pick first, so a good fit is not taken by a poor one.
        // Equal matches are ordered by window ID, not by the window list's
        // z-order, so a contested zone goes to the same window every time.
        jobs.sort {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            return $0.window.id < $1.window.id
        }

        var claimed: [CGDirectDisplayID: [CGRect]] = [:]
        var assignments: [Assignment] = []
        for job in jobs {
            let taken = claimed[job.window.screenID] ?? []
            let available = job.zones.filter { zone in
                !taken.contains { $0.intersects(zone.insetBy(dx: 0.5, dy: 0.5)) }
            }
            let voids = voidZones(screenID: job.window.screenID, work: job.window.work,
                                  gap: gap, claimed: taken, settings: settings)
            let pool = available + voids
            guard let frame = pool.max(by: {
                overlapQuality($0, job.window.frame) < overlapQuality($1, job.window.frame)
            }), overlapQuality(frame, job.window.frame) > 0.01 else {
                continue   // no space left, or nothing it really overlaps → leave free
            }
            claimed[job.window.screenID, default: []].append(frame)
            assignments.append(Assignment(id: job.window.id, frame: frame))
        }
        return assignments
    }

    /// The void zones produced by the zones already claimed on this screen.
    /// This is how the gap between two tiles becomes a target during Snap All.
    private static func voidZones(screenID: CGDirectDisplayID, work: CGRect, gap: CGFloat,
                                  claimed: [CGRect], settings: Settings) -> [CGRect] {
        guard !claimed.isEmpty else { return [] }
        let layout = SnapLayout()
        for (index, frame) in claimed.enumerated() {
            layout.register(SnapEntry(pid: 0, windowID: CGWindowID(index + 1),
                                      frame: frame, originalFrame: frame, screenID: screenID))
        }
        let visible = work.insetBy(dx: -gap, dy: -gap)
        return Zones.voidZones(screenID: screenID, layout: layout, visible: visible,
                               settings: settings)
    }

    /// Shape similarity between a zone and a window (intersection over union).
    static func overlapQuality(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        let interArea = inter.isNull ? 0 : inter.width * inter.height
        let union = a.width * a.height + b.width * b.height - interArea
        return union > 0 ? interArea / union : 0
    }
}
