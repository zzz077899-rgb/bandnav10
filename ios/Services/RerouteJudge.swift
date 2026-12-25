import Foundation

/// Decides when the route no longer fits the ride. No CoreLocation here, so it can be tested anywhere.
struct RerouteJudge {
    struct Fix {
        let time: Date
        /// Metres from the route line.
        let offRoute: Double
        /// GPS radius in metres.
        let accuracy: Double
        let mps: Double
        /// Degrees between the way the rider moves and the way the route goes, 0...180. Nil when unknown.
        let headingGap: Double?
        /// Metres to a U-turn the route asks for, if that comes next.
        var metresToUTurn: Double?
        /// Metres left to the destination.
        var remaining: Double = .infinity
    }

    enum Reason: String { case away, turnedOff, wrongWay }

    /// How far from the line still counts as on it, with perfect GPS.
    var baseMetres = 35.0

    private var since: [Reason: Date] = [:]
    private var wrongWayMetres = 0.0
    private var lastTime: Date?
    /// A cycle path can run well beside the mapped road. When a fresh route already starts this far
    /// away, that gap is normal and must not trigger another request.
    private var startGap = 0.0
    private var failures = 0
    private var notBefore = Date.distantPast

    init(baseMetres: Double = 35) { self.baseMetres = baseMetres }

    mutating func check(_ fix: Fix) -> Reason? {
        defer { lastTime = fix.time }
        // A poor fix proves nothing either way.
        guard fix.accuracy >= 0, fix.accuracy <= 40 else { return nil }
        // Looking for a parking spot is not a wrong turn.
        guard fix.remaining > 40 || fix.offRoute > 80 else {
            clear()
            return nil
        }

        let limit = max(baseMetres, fix.accuracy * 2 + 10, startGap + 20)
        let moving = fix.mps >= 1.5
        let gap = moving ? fix.headingGap : nil

        hold(.away, fix.offRoute > limit, fix.time)
        hold(.turnedOff, fix.offRoute > max(15, fix.accuracy * 1.5, startGap + 10) && (gap ?? 0) >= 50, fix.time)
        let turning = (fix.metresToUTurn ?? .infinity) < 60
        let backwards = (gap ?? 0) >= 135 && !turning
        hold(.wrongWay, backwards, fix.time)
        if backwards, let last = lastTime {
            wrongWayMetres += fix.mps * min(3, max(0, fix.time.timeIntervalSince(last)))
        } else {
            wrongWayMetres = 0
        }

        guard fix.time >= notBefore else { return nil }
        // Going the same way beside the line may just be poor GPS between tall buildings.
        let alongside = (gap ?? 90) < 30 && fix.offRoute < 60
        if held(.away, alongside ? 8 : 3, fix.time) { return .away }
        if held(.turnedOff, 3, fix.time) { return .turnedOff }
        if held(.wrongWay, 6, fix.time), wrongWayMetres >= 25 { return .wrongWay }
        return nil
    }

    mutating func succeeded(at time: Date, startGap: Double) {
        clear()
        failures = 0
        self.startGap = min(startGap, 60)
        notBefore = time.addingTimeInterval(10)
    }

    /// Seconds until the next try. The servers are free and shared, so it backs off.
    @discardableResult
    mutating func failed(at time: Date) -> TimeInterval {
        failures += 1
        let wait: TimeInterval = failures == 1 ? 4 : failures == 2 ? 8 : 15
        notBefore = time.addingTimeInterval(wait)
        return wait
    }

    private mutating func clear() {
        since = [:]
        wrongWayMetres = 0
    }

    private mutating func hold(_ reason: Reason, _ isTrue: Bool, _ time: Date) {
        if !isTrue { since[reason] = nil } else if since[reason] == nil { since[reason] = time }
    }

    private func held(_ reason: Reason, _ seconds: TimeInterval, _ time: Date) -> Bool {
        since[reason].map { time.timeIntervalSince($0) >= seconds } ?? false
    }
}
