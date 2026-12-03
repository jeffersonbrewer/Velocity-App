import Foundation

/// Follows the plate's center through a video, one frame at a time. Mirrors tracking.track_video
/// in the prototype: find the plate once, then each frame take a coarse position from template
/// matching and a sub-pixel center from the plate's outline.
public final class PlateTracker {
    public private(set) var times: [Double] = []
    public private(set) var xs: [Double] = []
    public private(set) var ys: [Double] = []
    public private(set) var rs: [Double] = []
    private var rounds: [Double] = []
    private var prev: PlateCircle?
    private var template: PlateTemplate?
    private var misses = 0
    private var lastGood: (c: PlateCircle, t: Double)?
    private var beforeLastGood: (c: PlateCircle, t: Double)?
    /// Plate radius from the first detection. The plate's apparent size changes only as it moves nearer
    /// or farther from the camera, which matters when the camera is close (1-2 m), so the radius gate
    /// follows recent well-supported fits, within a wide bound around this first one.
    private var refR: Double?
    private var recentR: [Double] = []
    private var lastTemplateTime = -Double.infinity
    private var lastSeenTime: Double?
    /// Whether the last accepted fit agreed closely with the template, so it can update the template and size.
    private var lastFitAgrees = true
    /// Fastest the plate can move, in plate radii per second (20 r/s is about 4.5 m/s for a 45 cm plate).
    public var maxRadiiPerSecond = 20.0
    private var frameWidth = 0, frameHeight = 0
    let minScore: Double

    /// Always search the prototype's full template box (slower; for checking against the prototype).
    public var alwaysTemplate = false
    /// Per-frame diagnostics (development only).
    public var log: ((String) -> Void)?

    /// Where the bar's plate is (upright image pixels), when the lifter picked it among several.
    public var hint: (x: Double, y: Double)?
    /// The last plate accepted, kept through misses so re-detection stays on the same plate.
    private var anchor: PlateCircle?

    public init(minScore: Double = 0.5, hint: (x: Double, y: Double)? = nil) {
        self.minScore = minScore
        self.hint = hint
    }

    /// Of every plate in the frame, the bar's: the right size, nearest where it was last seen
    /// (or where the lifter tapped), otherwise the strongest circle. Plates lying around the gym
    /// are never taken over the one being followed.
    /// The radius to gate fits against: median of recent well-supported fits, or the first detection.
    private var gateR: Double? {
        guard let first = refR else { return nil }
        guard recentR.count >= 3 else { return first }
        return Stats.median(recentR)
    }

    private func radiusOK(_ r: Double, tol: Double = 0.12) -> Bool {
        guard let first = refR, let g = gateR else { return true }
        return abs(r - g) <= tol * g && abs(r - first) <= 0.2 * first
    }

    /// The template's score at a candidate: other round things (ductwork, other plates, lights) score low.
    private func looksLikePlate(_ gray: GrayImage, _ c: PlateCircle) -> Bool {
        guard let tpl = template else { return true }
        guard let m = tpl.match(gray, px: c.x, py: c.y, search: Int(c.r * 0.1) + 8) else { return false }
        log?(String(format: "  candidate %.0f,%.0f r=%.0f tpl=%.2f", c.x, c.y, c.r, m.score))
        return m.score >= Self.plateScore
    }

    /// Lowest template score that still counts as the plate.
    static let plateScore = 0.35

    private func redetect(_ gray: GrayImage, time: Double) -> PlateCircle? {
        var all = PlateDetector.detectAll(gray, maxCount: 4)
        if refR != nil { all = all.filter { radiusOK($0.r, tol: 0.15) } }
        // Out of reach: farther than the plate could have moved since it was last seen.
        if let a = anchor, let seen = lastSeenTime {
            let reach = maxRadiiPerSecond * max(time - seen, 0) * a.r + 1.0 * a.r
            all = all.filter { hypot($0.x - a.x, $0.y - a.y) <= reach }
        }
        all = all.filter { looksLikePlate(gray, $0) }
        guard !all.isEmpty else { return nil }
        let target = anchor.map { ($0.x, $0.y) } ?? hint.map { ($0.x, $0.y) }
        guard let (tx, ty) = target else { return all.first }
        let best = all.min { hypot($0.x - tx, $0.y - ty) < hypot($1.x - tx, $1.y - ty) }!
        // While following a plate, a circle far off to the side is another plate: wait for ours.
        // (Up and down is how the bar moves, so allow plenty of vertical distance.)
        if let a = anchor, abs(best.x - a.x) > 1.0 * a.r { return nil }
        return best
    }

    /// The latest plate position, for drawing an overlay.
    public var current: PlateCircle? { prev }

    /// Process one frame. time is the frame's presentation time in seconds.
    @discardableResult
    public func add(_ gray: GrayImage, time: Double) -> PlateCircle? {
        frameWidth = gray.width; frameHeight = gray.height
        times.append(time)
        var circle: PlateCircle? = nil
        if let p = prev {
            circle = step(gray, prev: p, time: time)
        } else {
            circle = redetect(gray, time: time)
            lastFitAgrees = true
            if let log { log(String(format: "t=%.4f REDETECT %@", time, circle.map { String(format: "%.0f,%.0f r=%.0f sup=%d", $0.x, $0.y, $0.r, $0.support) } ?? "none")) }
            if let c = circle, refR == nil {
                refR = c.r
                template = PlateTemplate(image: gray, cx: c.x, cy: c.y, r: c.r)
                lastTemplateTime = time
            }
        }
        if let c = circle {
            if c.support >= CircleFit.nRays / 2 && lastFitAgrees {
                recentR = Array((recentR + [c.r]).suffix(15))
                // Refresh the template now and then so it keeps up with the plate's size and background.
                if template != nil, time - lastTemplateTime >= 0.25, c.support >= CircleFit.nRays * 2 / 3,
                   let t = PlateTemplate(image: gray, cx: c.x, cy: c.y, r: c.r) {
                    template = t; lastTemplateTime = time
                }
            }
            lastSeenTime = time
            xs.append(c.x); ys.append(c.y); rs.append(c.r)
            rounds.append(c.roundness)
            misses = 0
            prev = c
            anchor = c
            beforeLastGood = lastGood
            lastGood = (c, time)
        } else {
            xs.append(.nan); ys.append(.nan); rs.append(.nan)
            // After losing the plate for a few frames, search the whole frame again: the last
            // accepted circle may be slightly off, and searching around it can fail forever.
            misses += 1
            if template == nil || misses >= 3 { prev = nil }
            lastGood = nil; beforeLastGood = nil
        }
        return circle
    }

    private func step(_ gray: GrayImage, prev: PlateCircle, time: Double) -> PlateCircle? {
        let dt = lastSeenTime.map { max(time - $0, 1.0 / 240) } ?? 1.0 / 30
        var templateFound = template == nil
        func accept(_ c: PlateCircle?, guessX: Double, guessY: Double) -> PlateCircle? {
            // Reject fits that jump implausibly or change size, which signal a wrong edge. The size gate
            // follows recent fits (see gateR) but stays within 20% of the first detection, so the fit
            // cannot creep inward to the hub ring while a leg passes in front.
            // Without a template match, only a strong, well-supported outline right where the plate just was.
            guard let c, templateFound || (c.support >= CircleFit.nRays * 2 / 3 && misses == 0), radiusOK(c.r), hypot(c.x - guessX, c.y - guessY) <= 0.3 * prev.r,
                  hypot(c.x - prev.x, c.y - prev.y) <= maxRadiiPerSecond * dt * prev.r + 0.05 * prev.r else { return nil }
            return c
        }
        // Coarse position from template matching, then a sub-pixel center from the plate's outline,
        // as in the prototype. The outline fit needs this accurate guess: under motion blur it is
        // pulled toward wherever it starts, so a guess predicted from earlier frames is not enough.
        // To save time, first search a small box around the predicted position, and fall back to
        // the prototype's full search box if the best match lands on the small box's edge.
        var px = prev.x, py = prev.y
        if let a = lastGood, let b = beforeLastGood, a.t > b.t, time - a.t < 0.05 {
            let k = (time - a.t) / (a.t - b.t)
            px = a.c.x + (a.c.x - b.c.x) * k
            py = a.c.y + (a.c.y - b.c.y) * k
        }
        var gx = prev.x, gy = prev.y
        if let tpl = template {
            let small = Int(prev.r * 0.2) + 8
            var m = alwaysTemplate ? nil : tpl.match(gray, px: px, py: py, search: small)
            if let mm = m, abs(mm.x - px) > Double(small) - 10 || abs(mm.y - py) > Double(small) - 10 || mm.score < minScore {
                m = nil
            }
            if m == nil { m = tpl.match(gray, px: prev.x, py: prev.y, search: Int(prev.r * 0.6) + 8) }
            if let m, m.score >= minScore { gx = m.x; gy = m.y }
            // A weaker match still says the plate is here (motion blur lowers the score); other round
            // things in a gym, like ductwork rings, score well below this.
            if let m, m.score >= Self.plateScore { templateFound = true }
            if let log { log(String(format: "t=%.4f tpl=%.2f at %.0f,%.0f", time, m?.score ?? -1, m?.x ?? -1, m?.y ?? -1)) }
        }
        // Look for the rim near the expected radius only: close to the camera, the bench pad or a leg
        // next to a dark plate can give a stronger edge farther out.
        let fit = CircleFit.refine(gray, x: gx, y: gy, r: gateR ?? prev.r, band: 0.15)
        var out = accept(fit, guessX: gx, guessY: gy)
        // When the outline fit wanders from the template's position (part of the rim hidden or blending
        // into a dark background), trust the template's center for this frame instead of losing the plate.
        if templateFound, let f = out ?? fit, hypot(f.x - gx, f.y - gy) > 0.08 * prev.r, let g = gateR {
            out = accept(PlateCircle(x: gx, y: gy, r: g, roundness: f.roundness, support: 0), guessX: gx, guessY: gy)
        } else if templateFound, out == nil, fit == nil, let g = gateR {
            out = accept(PlateCircle(x: gx, y: gy, r: g, roundness: 1, support: 0), guessX: gx, guessY: gy)
        }
        if let o = out { lastFitAgrees = o.support > 0 && hypot(o.x - gx, o.y - gy) <= 0.08 * prev.r }
        if let log, let f = fit { log(String(format: "t=%.4f fit %.0f,%.0f r=%.0f sup=%d round=%.2f %@", time, f.x, f.y, f.r, f.support, f.roundness, out == nil ? "REJ" : "ok")) }
        return out
    }

    /// The finished track. Frame times are made relative to the first frame.
    public func finish() -> Track {
        let t0 = times.first ?? 0
        var t = times.map { $0 - t0 }
        // Fall back to an even 240 fps grid if the timestamps are unusable.
        if t.count >= 2, zip(t.dropFirst(), t).contains(where: { $0 <= $1 }) {
            t = (0..<t.count).map { Double($0) / 240 }
        }
        let duration = t.last ?? 0
        let fps = duration > 0 ? Double(t.count - 1) / duration : 240
        return Track(fps: fps, t: t, x: xs, y: ys, r: rs,
                     roundness: rounds.isEmpty ? .nan : Stats.median(rounds),
                     frameWidth: frameWidth, frameHeight: frameHeight)
    }
}
