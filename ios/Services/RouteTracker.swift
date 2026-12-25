import Foundation

/// Where the rider is along the route, in metres from its start. Distances follow the road,
/// not a straight line, and the position never jumps to another leg that happens to be close.
struct RouteTracker {
    struct Point { let lat, lon: Double }

    private let x: [Double], y: [Double]
    private let lengths: [Double]
    private let lat0: Double, lon0: Double, metresPerLon: Double
    /// Metres from the start to each step's maneuver.
    let stepAt: [Double]

    private(set) var along: Double?
    private(set) var offRoute = 0.0
    private(set) var stepIndex = 0

    var total: Double { lengths.last ?? 0 }
    var remaining: Double { max(0, total - (along ?? 0)) }

    init?(points: [Point], steps: [Point]) {
        guard points.count >= 2, let origin = points.first else { return nil }
        let metresPerLat = 111_320.0
        let perLon = metresPerLat * cos(origin.lat * .pi / 180)
        let px = points.map { ($0.lon - origin.lon) * perLon }, py = points.map { ($0.lat - origin.lat) * metresPerLat }
        var sums = [0.0]
        for i in 1..<points.count { sums.append(sums[i - 1] + hypot(px[i] - px[i - 1], py[i] - py[i - 1])) }

        // Steps come in order, so each is looked for after the one before it.
        var at: [Double] = [], from = 0
        for step in steps {
            let sx = (step.lon - origin.lon) * perLon, sy = (step.lat - origin.lat) * metresPerLat
            var best = from, bestGap = Double.infinity
            for i in from..<points.count {
                let gap = hypot(px[i] - sx, py[i] - sy)
                if gap < bestGap { best = i; bestGap = gap }
                if gap < 1.5 { break }
            }
            at.append(sums[best]); from = best
        }
        (x, y, lengths, stepAt) = (px, py, sums, at)
        (lat0, lon0, metresPerLon) = (origin.lat, origin.lon, perLon)
        stepIndex = steps.count > 1 ? 1 : 0
    }

    mutating func reset() {
        along = nil
        offRoute = 0
        stepIndex = stepAt.count > 1 ? 1 : 0
    }

    mutating func update(lat: Double, lon: Double) {
        let hx = (lon - lon0) * metresPerLon, hy = (lat - lat0) * 111_320.0
        var hit = nearest(hx, hy, in: 0...total)
        if let s = along {
            let local = nearest(hx, hy, in: max(0, s - 30)...min(total, s + 250), from: s)
            if local.gap < 35 || local.gap <= hit.gap + 15 { hit = local }
        }
        along = hit.at
        offRoute = hit.gap
        // GPS wobble at a junction must not bring back the turn just made.
        while stepIndex > 1, hit.at < stepAt[stepIndex - 1] - 40 { stepIndex -= 1 }
        while stepIndex < stepAt.count - 1, hit.at > stepAt[stepIndex] + 5 { stepIndex += 1 }
    }

    /// Degrees between a direction of travel and the route here. Where the route turns, crosses itself
    /// or comes back along the same road, the part that fits best counts.
    func headingGap(lat: Double, lon: Double, course: Double) -> Double? {
        guard let s = along else { return nil }
        let hx = (lon - lon0) * metresPerLon, hy = (lat - lat0) * 111_320.0
        let reach = max(35, offRoute + 15)
        var best: Double?
        for i in 1..<x.count where lengths[i] >= s - 60 && lengths[i - 1] <= s + 250 {
            let vx = x[i] - x[i - 1], vy = y[i] - y[i - 1], len = lengths[i] - lengths[i - 1]
            guard len > 0 else { continue }
            let t = min(1, max(0, ((hx - x[i - 1]) * vx + (hy - y[i - 1]) * vy) / (len * len)))
            guard hypot(hx - x[i - 1] - t * vx, hy - y[i - 1] - t * vy) <= reach else { continue }
            let way = atan2(vx, vy) * 180 / .pi
            let gap = abs((way - course + 900).truncatingRemainder(dividingBy: 360) - 180)
            best = min(best ?? 180, gap)
        }
        return best
    }

    func distance(toStep i: Int) -> Double { max(0, stepAt[i] - (along ?? 0)) }

    /// With `last`, a far-off part of the route must fit clearly better to win: a parallel street or
    /// the way back on the same road is not where the rider is yet. Going backwards costs more.
    private func nearest(_ hx: Double, _ hy: Double, in range: ClosedRange<Double>, from last: Double? = nil) -> (at: Double, gap: Double) {
        var best = (at: range.lowerBound, gap: Double.infinity), bestCost = Double.infinity
        for i in 1..<x.count where lengths[i] >= range.lowerBound && lengths[i - 1] <= range.upperBound {
            let vx = x[i] - x[i - 1], vy = y[i] - y[i - 1], len = lengths[i] - lengths[i - 1]
            guard len > 0 else { continue }
            var t = ((hx - x[i - 1]) * vx + (hy - y[i - 1]) * vy) / (len * len)
            t = min(max(t, max(0, (range.lowerBound - lengths[i - 1]) / len)), min(1, (range.upperBound - lengths[i - 1]) / len))
            let gap = hypot(hx - x[i - 1] - t * vx, hy - y[i - 1] - t * vy)
            let at = lengths[i - 1] + t * len
            let step = at - (last ?? at)
            let cost = gap + (step >= 0 ? 0.1 * step : -0.3 * step)
            if cost < bestCost - 0.01 { best = (at, gap); bestCost = cost }
        }
        return best
    }
}

/// When to buzz for a turn and when to swap the map for the big arrow.
struct TurnCues {
    private var early: String?, near: String?

    /// Metres before a turn, growing with speed. Two extra seconds cover the trip to the wrist.
    static func earlyMetres(_ mps: Double) -> Double { max(60, mps * 7) + mps * 2 }
    static func nearMetres(_ mps: Double) -> Double { max(20, mps * 3) + mps * 2 }
    /// The map upload takes seconds and would delay a cue, so it stops before the first one.
    static func bigArrowMetres(_ mps: Double) -> Double { earlyMetres(mps) + mps * 5 }

    /// True at most twice per turn: once to get ready and once to act.
    mutating func shouldBuzz(turn: String, metres: Double, mps: Double) -> Bool {
        if metres <= Self.nearMetres(mps) {
            guard near != turn else { return false }
            near = turn
            early = turn
            return true
        }
        if metres <= Self.earlyMetres(mps), early != turn {
            early = turn
            return true
        }
        return false
    }

    mutating func reset() { early = nil; near = nil }
}
