import Foundation
import CoreLocation
import MapKit

/// A step ends where its maneuver happens, which is how `NavigationEngine` measures distance to a turn.
struct NavRouteStep {
    let maneuver: TurnManeuver
    let distance: CLLocationDistance
    let streetName: String
    let endCoordinate: CLLocationCoordinate2D
}

/// A route from either OSRM or Valhalla. A class so a new route has a new identity.
final class NavRoute {
    let polyline: MKPolyline
    let steps: [NavRouteStep]
    /// Expected travel time in seconds, or 0 when the router gave none.
    let duration: TimeInterval

    fileprivate lazy var points: [MKMapPoint] = Array(
        UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount)
    )

    /// Metres from the route start to each point.
    fileprivate lazy var lengths: [CLLocationDistance] = {
        guard let first = points.first else { return [] }
        let metre = MKMapPointsPerMeterAtLatitude(first.coordinate.latitude)
        var lengths = [0.0]
        for (a, b) in zip(points, points.dropFirst()) {
            lengths.append(lengths[lengths.count - 1] + hypot(b.x - a.x, b.y - a.y) / metre)
        }
        return lengths
    }()

    init(polyline: MKPolyline, steps: [NavRouteStep], duration: TimeInterval = 0) {
        self.polyline = polyline
        self.steps = steps
        self.duration = duration
    }
}

/// An arrow drawn over the route where it turns.
struct TurnArrow: Identifiable {
    let id: Int
    let shaft: [CLLocationCoordinate2D]
    let bearing: CLLocationDirection
}

extension NavRoute {
    /// Metres and seconds left, measured along the route from the point nearest the rider.
    func remaining(from rider: CLLocationCoordinate2D) -> (metres: CLLocationDistance, seconds: TimeInterval)? {
        guard let total = lengths.last, total > 0 else { return nil }
        let here = MKMapPoint(rider)
        guard let nearest = points.indices.min(by: { points[$0].distance(to: here) < points[$1].distance(to: here) }) else { return nil }
        let left = total - lengths[nearest]
        return (left, duration * left / total)
    }

    /// Where a coordinate lies: metres from the start, and metres off to the side.
    func place(of coordinate: CLLocationCoordinate2D) -> (along: CLLocationDistance, offset: CLLocationDistance)? {
        let here = MKMapPoint(coordinate)
        let metre = MKMapPointsPerMeterAtLatitude(coordinate.latitude)
        var best: (along: CLLocationDistance, offset: CLLocationDistance)?
        for i in points.indices.dropLast() {
            let hit = RoadSigns.project(here, points[i], points[i + 1])
            let offset = hit.distance / metre
            if offset < best?.offset ?? .infinity {
                best = (lengths[i] + (lengths[i + 1] - lengths[i]) * hit.fraction, offset)
            }
        }
        return best
    }

    /// The spot this many metres from the start, and the compass direction of the route there.
    func point(at along: CLLocationDistance) -> (coordinate: CLLocationCoordinate2D, bearing: CLLocationDirection)? {
        guard points.count >= 2, let total = lengths.last else { return nil }
        let s = min(max(along, 0), total)
        var i = max(1, lengths.firstIndex { $0 >= s } ?? points.count - 1)
        // Doubled points have no direction.
        while i < points.count - 1, lengths[i] == lengths[i - 1] { i += 1 }
        let a = points[i - 1], b = points[i]
        let span = lengths[i] - lengths[i - 1]
        let t = span > 0 ? min(1, max(0, (s - lengths[i - 1]) / span)) : 0
        let bearing = (atan2(b.x - a.x, a.y - b.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return (MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t).coordinate, bearing)
    }

    /// The route thinned out to at most about `maxPoints`, at least 25 m apart.
    func sampled(maxPoints: Int) -> [CLLocationCoordinate2D] {
        guard let total = lengths.last, let last = points.last else { return [] }
        let gap = max(25, total / Double(maxPoints))
        var kept: [CLLocationCoordinate2D] = []
        var next = 0.0
        for (point, length) in zip(points, lengths) where length >= next {
            kept.append(point.coordinate)
            next = length + gap
        }
        kept.append(last.coordinate)
        return kept
    }

    /// The next two turns ahead of the rider.
    func turnArrows(from rider: CLLocationCoordinate2D) -> [TurnArrow] {
        guard points.count > 2 else { return [] }
        func point(at s: Double) -> MKMapPoint {
            guard let i = lengths.firstIndex(where: { $0 >= s }), i > 0 else {
                return s <= 0 ? points[0] : points[points.count - 1]
            }
            let span = lengths[i] - lengths[i - 1]
            let t = span > 0 ? (s - lengths[i - 1]) / span : 0
            return MKMapPoint(x: points[i - 1].x + (points[i].x - points[i - 1].x) * t,
                              y: points[i - 1].y + (points[i].y - points[i - 1].y) * t)
        }
        func angle(_ a: MKMapPoint, _ b: MKMapPoint) -> Double { atan2(b.y - a.y, b.x - a.x) }

        let here = MKMapPoint(rider)
        let riderAt = points.indices.min {
            points[$0].distance(to: here) < points[$1].distance(to: here)
        } ?? 0

        var arrows: [TurnArrow] = []
        var drawnUpTo = lengths[riderAt]
        for i in 1..<(points.count - 1) where arrows.count < 2 && lengths[i] > drawnUpTo {
            let s = lengths[i]
            let turn = angle(points[i], point(at: s + 25)) - angle(point(at: s - 25), points[i])
            guard abs(atan2(sin(turn), cos(turn))) > .pi / 5 else { continue }

            var shaft = [point(at: s - 45)]
            shaft += points.indices.filter { lengths[$0] > s - 45 && lengths[$0] < s + 38 }.map { points[$0] }
            shaft.append(point(at: s + 38))
            // Map points grow southward, so atan2 from east turns clockwise into a compass bearing.
            let heading = angle(point(at: s + 28), shaft[shaft.count - 1]) * 180 / .pi + 90
            arrows.append(TurnArrow(id: i, shaft: shaft.map(\.coordinate), bearing: heading))
            drawnUpTo = s + 52
        }
        return arrows
    }
}

/// Motorcycle routing with the Valhalla `motor_scooter` profile.
enum ValhallaRouter {
    private struct Response: Decodable { let trip: Trip }
    private struct Trip: Decodable {
        let legs: [Leg]
        let summary: Summary?
    }
    private struct Summary: Decodable { let time: Double? }
    private struct Leg: Decodable {
        let shape: String
        let maneuvers: [Maneuver]
    }
    private struct Maneuver: Decodable {
        let type: Int
        let length: Double
        let begin_shape_index: Int
        let street_names: [String]?
    }

    static func route(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        destinationName: String
    ) async throws -> NavRoute {
        let request: [String: Any] = [
            "locations": [
                ["lat": origin.latitude, "lon": origin.longitude],
                ["lat": destination.latitude, "lon": destination.longitude]
            ],
            "costing": "motor_scooter",
            "directions_options": ["units": "kilometers"]
        ]
        var components = URLComponents(string: "https://valhalla1.openstreetmap.de/route")!
        let json = try JSONSerialization.data(withJSONObject: request)
        components.queryItems = [URLQueryItem(name: "json", value: String(decoding: json, as: UTF8.self))]
        let data = try await RouteRequest.data(from: components.url!)
        let trip = try JSONDecoder().decode(Response.self, from: data).trip
        guard let leg = trip.legs.first else {
            throw URLError(.cannotParseResponse)
        }

        let points = decodePolyline6(leg.shape)
        let steps = leg.maneuvers.map { maneuver in
            NavRouteStep(
                maneuver: turn(for: maneuver.type),
                distance: maneuver.length * 1000,
                streetName: maneuver.street_names?.first { !$0.isEmpty } ?? destinationName,
                endCoordinate: points[min(maneuver.begin_shape_index, points.count - 1)]
            )
        }
        return NavRoute(polyline: MKPolyline(coordinates: points, count: points.count), steps: steps, duration: trip.summary?.time ?? 0)
    }

    // Valhalla DirectionsLeg.Maneuver.Type values.
    static func turn(for type: Int) -> TurnManeuver {
        switch type {
        case 4, 5, 6: return .arrive
        case 10, 11: return .turnRight
        case 14, 15: return .turnLeft
        case 12, 13: return .uTurn
        case 9, 18, 20, 23, 37: return .slightRight
        case 16, 19, 21, 24, 38: return .slightLeft
        default: return .straight
        }
    }

    static func decodePolyline6(_ encoded: String) -> [CLLocationCoordinate2D] {
        let bytes = Array(encoded.utf8)
        var index = 0
        var lat = 0
        var lon = 0
        var points: [CLLocationCoordinate2D] = []

        func nextDelta() -> Int {
            var result = 0
            var shift = 0
            var chunk = 0
            repeat {
                chunk = Int(bytes[index]) - 63
                index += 1
                result |= (chunk & 0x1f) << shift
                shift += 5
            } while chunk >= 0x20 && index < bytes.count
            return result & 1 != 0 ? ~(result >> 1) : result >> 1
        }

        while index < bytes.count {
            lat += nextDelta()
            lon += nextDelta()
            points.append(CLLocationCoordinate2D(latitude: Double(lat) / 1e6, longitude: Double(lon) / 1e6))
        }
        return points
    }
}
