import CoreLocation
import MapKit

/// A street to draw on the band's map.
struct MapRoad {
    let points: [MKMapPoint]
    let bounds: MKMapRect
    /// In pixels at one metre to a pixel.
    let width: CGFloat
    let isMajor: Bool

    init(points: [MKMapPoint], kind: String) {
        self.points = points
        bounds = points.reduce(MKMapRect.null) { $0.union(MKMapRect(x: $1.x, y: $1.y, width: 0, height: 0)) }
        let base = kind.replacingOccurrences(of: "_link", with: "")
        isMajor = ["motorway", "trunk", "primary", "secondary"].contains(base)
        let isPath = ["cycleway", "path", "footway", "pedestrian"].contains(base)
        width = isMajor ? 15 : base == "tertiary" ? 11 : isPath ? 4 : 7
    }
}

/// Speed limits, speed cameras and traffic lights along one route, from OpenStreetMap.
/// OSM is not complete, so anything it does not know is simply left out.
struct RoadSigns {
    enum Hazard: String {
        case camera = "cam"
        case signal = "sig"
    }

    struct Limit {
        let kmh: Int
        let points: [MKMapPoint]
    }

    let limits: [Limit]
    /// Metres from the route start, in order.
    let cameras: [CLLocationDistance]
    let signals: [CLLocationDistance]

    static let cameraMeters = 500.0
    static let signalMeters = 150.0

    /// The limit of the road under the rider that also runs the way the rider is heading.
    func limit(at rider: CLLocationCoordinate2D, heading: CLLocationDirection) -> Int? {
        let here = MKMapPoint(rider)
        let metre = MKMapPointsPerMeterAtLatitude(rider.latitude)
        var best: (metres: Double, kmh: Int)?
        for limit in limits {
            for (a, b) in zip(limit.points, limit.points.dropFirst()) {
                let metres = Self.project(here, a, b).distance / metre
                guard metres < 20, metres < best?.metres ?? .infinity else { continue }
                // Map points grow southward, so this turns clockwise from north like a compass.
                let bearing = atan2(b.x - a.x, a.y - b.y) * 180 / .pi
                // Either way along the road counts.
                let off = abs(sin((bearing - heading) * .pi / 180))
                guard off < 0.6 else { continue }
                best = (metres, limit.kmh)
            }
        }
        return best?.kmh
    }

    /// The nearest camera ahead, or else the nearest traffic light.
    func next(from along: CLLocationDistance) -> (kind: Hazard, metres: CLLocationDistance)? {
        if let camera = cameras.first(where: { $0 > along }), camera - along <= Self.cameraMeters {
            return (.camera, camera - along)
        }
        if let signal = signals.first(where: { $0 > along }), signal - along <= Self.signalMeters {
            return (.signal, signal - along)
        }
        return nil
    }

    /// Distance from `p` to the segment, and how far along it the closest point is (0...1).
    static func project(_ p: MKMapPoint, _ a: MKMapPoint, _ b: MKMapPoint) -> (distance: Double, fraction: Double) {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared)) : 0
        return (hypot(p.x - a.x - t * dx, p.y - a.y - t * dy), t)
    }

    // MARK: - Loading

    private struct Response: Decodable { let elements: [Element] }
    private struct Element: Decodable {
        let type: String
        let lat: Double?
        let lon: Double?
        let tags: [String: String]?
        let geometry: [Point]?
    }
    private struct Point: Decodable { let lat: Double; let lon: Double }

    private static let servers = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
    ]

    static func load(along route: NavRoute, mode: TravelMode) async -> RoadSigns? {
        let line = route.sampled(maxPoints: 250)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
            .joined(separator: ",")
        guard !line.isEmpty else { return nil }
        let query = """
        [out:json][timeout:20];
        (way(around:20,\(line))[highway][maxspeed];
        node(around:20,\(line))[highway~"^(speed_camera|traffic_signals)$"];);
        out tags geom;
        """
        for server in servers {
            if Task.isCancelled { return nil }
            guard let data = await post(query, to: server),
                  let elements = try? JSONDecoder().decode(Response.self, from: data).elements else { continue }
            return build(elements, route: route, mode: mode)
        }
        return nil
    }

    /// Every street within sight of the route. Apart from the signs, because it is a bigger download.
    static func loadRoads(along route: NavRoute, paths: Bool) async -> [MapRoad]? {
        let line = route.sampled(maxPoints: 120)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
            .joined(separator: ",")
        guard !line.isEmpty else { return nil }
        let query = """
        [out:json][timeout:25];
        way(around:220,\(line))[highway~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street\(paths ? "|cycleway|path|footway|pedestrian" : ""))(_link)?$"];
        out tags geom;
        """
        for server in servers {
            if Task.isCancelled { return nil }
            guard let data = await post(query, to: server) else { continue }
            let roads = await Task.detached { () -> [MapRoad]? in
                guard let elements = try? JSONDecoder().decode(Response.self, from: data).elements else { return nil }
                return elements.compactMap { element in
                    guard let geometry = element.geometry, geometry.count >= 2 else { return nil }
                    return MapRoad(points: geometry.map {
                        MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
                    }, kind: element.tags?["highway"] ?? "")
                }
            }.value
            if let roads { return roads }
        }
        return nil
    }

    private static func post(_ query: String, to server: String) async -> Data? {
        var request = URLRequest(url: URL(string: server)!, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("BandNav10-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let escaped = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("data=\(escaped)".utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    private static func build(_ elements: [Element], route: NavRoute, mode: TravelMode) -> RoadSigns {
        let motorcycle = mode == .motor
        var limits: [Limit] = []
        var cameras: [Double] = []
        var signals: [Double] = []
        for element in elements {
            let tags = element.tags ?? [:]
            if element.type == "way", let geometry = element.geometry {
                // Limits and cameras are meant for motor traffic.
                if mode == .bike { continue }
                // Scooters are not on motorways, which often run right above the street below.
                if motorcycle, tags["highway"]?.hasPrefix("motorway") == true { continue }
                let text = (motorcycle ? tags["maxspeed:motorcycle"] : nil) ?? tags["maxspeed"]
                guard let kmh = text.flatMap({ Int($0) }) else { continue }
                limits.append(Limit(kmh: kmh, points: geometry.map {
                    MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
                }))
            } else if element.type == "node", let lat = element.lat, let lon = element.lon,
                      let place = route.place(of: CLLocationCoordinate2D(latitude: lat, longitude: lon)), place.offset <= 25 {
                if tags["highway"] == "speed_camera" { if mode != .bike { cameras.append(place.along) } } else { signals.append(place.along) }
            }
        }
        return RoadSigns(limits: limits, cameras: cameras.sorted(), signals: signals.sorted())
    }
}
