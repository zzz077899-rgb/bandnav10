import CoreLocation
import Foundation

/// The two portrait screens the user can pick between.
enum BandLayout: String {
    /// Big arrow, progress rim, small map.
    case turn
    /// Mini map with the rider as a red dot.
    case map

    static let key = "band_layout"
    static var current: BandLayout {
        UserDefaults.standard.string(forKey: key).flatMap(BandLayout.init) ?? .turn
    }
}

/// The extra things the band shows while riding. The phone's own picture of the band uses it too.
@MainActor
struct BandHud {
    let eta: String?
    let limitKmh: Int?
    let hazard: RoadSigns.Hazard?
    let hazardIn: String?
    let isTurnNear: Bool
    let isArrived: Bool
    let destination: String
    let minutes: Int?
    let kilometres: String?

    init(_ engine: NavigationEngine, step: NavStepInfo) {
        let rider = engine.userLocation?.coordinate
        let route = engine.activeRoute
        if let rider, let left = route?.remaining(from: rider), left.seconds > 0 {
            eta = Date().addingTimeInterval(left.seconds)
                .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        } else {
            eta = nil
        }
        limitKmh = rider.flatMap { engine.roadSigns?.limit(at: $0, heading: engine.headingDegrees) }
        let ahead = rider.flatMap { route?.place(of: $0) }.flatMap { engine.roadSigns?.next(from: $0.along) }
        hazard = ahead?.kind
        hazardIn = ahead.map { "\(max(10, Int(($0.metres / 10).rounded()) * 10)) m" }

        // Keep these two in step with pickView() in band-app/src/pages/index/index.ux.
        let lead = Double(engine.speedKmh) / 3.6 * NavilConstants.vibrateLeadSeconds
        isTurnNear = step.maneuver != .straight && step.maneuver != .arrive
            && step.distanceMeters - lead <= NavilConstants.vibrateShortMeters
        isArrived = step.maneuver == .arrive && step.distanceMeters <= 20

        isAlmostThere = step.maneuver == .arrive && step.distanceMeters <= 40

        destination = engine.destinationName
        minutes = engine.tripStart.map { max(1, Int((Date().timeIntervalSince($0) / 60).rounded())) }
        kilometres = engine.tripMeters >= 100 ? String(format: "%.1f", engine.tripMeters / 1000) : nil
    }

    /// The band rounds to 5 m, so it can call it an arrival slightly before `isArrived` does.
    private let isAlmostThere: Bool

    var message: [String: Any] {
        var fields: [String: Any] = ["layout": BandLayout.current.rawValue]
        fields["eta"] = eta
        fields["limit"] = limitKmh
        fields["hazard"] = hazard?.rawValue
        fields["hazardIn"] = hazardIn
        if isAlmostThere {
            fields["dest"] = destination
            fields["minutes"] = minutes
            fields["km"] = kilometres
        }
        return fields
    }
}
