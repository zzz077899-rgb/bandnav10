import Foundation
import CoreLocation
import MapKit
import Combine

enum TravelMode: String, CaseIterable, Identifiable {
    case motor, car, walk

    var id: String { rawValue }

    var label: String {
        switch self {
        case .motor: return "機車"
        case .car: return "汽車"
        case .walk: return "步行"
        }
    }

    var symbolName: String {
        switch self {
        case .motor: return "motorcycle"
        case .car: return "car"
        case .walk: return "figure.walk"
        }
    }
}

@MainActor
final class NavigationEngine: NSObject, ObservableObject {
    @Published var userLocation: CLLocation?
    @Published var speedKmh: Int = 0
    @Published var headingDegrees: CLLocationDirection = 0
    @Published var searchResults: [MKMapItem] = []
    @Published var activeRoute: NavRoute? {
        didSet {
            guard activeRoute !== oldValue else { return }
            loadRoadSigns()
        }
    }
    @Published private(set) var roadSigns: RoadSigns?
    private var roadSignsTask: Task<Void, Never>?
    /// Streets around the route, for the band's map.
    private(set) var mapRoads: [MapRoad] = []
    private var mapRoadsTask: Task<Void, Never>?
    /// When this trip began and how far it has gone, for the arrival screen.
    private(set) var tripStart: Date?
    private(set) var tripMeters: CLLocationDistance = 0
    @Published var destinationName: String = ""
    @Published var currentStep: NavStepInfo?
    @Published var isNavigating: Bool = false {
        didSet {
            guard isNavigating != oldValue else { return }
            // A course from before this trip is stale; let the compass seed the map until GPS has one.
            if isNavigating {
                hasCourse = false
                tripStart = Date()
                tripMeters = 0
            }
            refreshLocationUpdates()
        }
    }
    private var hasCourse = false
    private var isInForeground = true
    @Published var isRerouting: Bool = false
    @Published private(set) var isSimulating: Bool = false
    @Published var errorMessage: String?
    @Published private(set) var travelMode = TravelMode(rawValue: UserDefaults.standard.string(forKey: "travel_mode") ?? "") ?? .motor

    private let locationManager = CLLocationManager()
    private var activeDestination: MKMapItem?
    private var offRouteStreak: Int = 0
    private var lastRerouteDate: Date = .distantPast
    private var stepIndex: Int = 0
    private var arrivalTask: Task<Void, Never>?
    private var trackedTurn: CLLocation?
    private var closestTurnMeters = CLLocationDistance.greatestFiniteMagnitude
    private var routeRequestId = 0
    private var simulationTask: Task<Void, Never>?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 3
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    func requestLocationPermission() {
        startUpdatesIfAuthorized()
    }

    func setForeground(_ foreground: Bool) {
        isInForeground = foreground
        refreshLocationUpdates()
    }

    /// GPS stays on in the background only for a route or the HUD; otherwise it stops with the app.
    private func refreshLocationUpdates() {
        let status = locationManager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
        let needsBackground = isNavigating || UserDefaults.standard.bool(forKey: "hud_without_route")
        if isInForeground || needsBackground {
            startUpdatesIfAuthorized()
        } else {
            locationManager.stopUpdatingLocation()
            locationManager.stopUpdatingHeading()
            locationManager.allowsBackgroundLocationUpdates = false
        }
    }

    private func startUpdatesIfAuthorized() {
        switch locationManager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            let needsBackground = isNavigating || UserDefaults.standard.bool(forKey: "hud_without_route")
            locationManager.allowsBackgroundLocationUpdates = needsBackground
            locationManager.showsBackgroundLocationIndicator = needsBackground
            locationManager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                locationManager.startUpdatingHeading()
            }
            if errorMessage?.hasPrefix("GPS error") == true || errorMessage?.hasPrefix("沒有定位權限") == true {
                errorMessage = nil
            }
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            errorMessage = "沒有定位權限，請到 iPhone 設定 > 手環導航 > 位置開啟。"
        @unknown default:
            locationManager.requestWhenInUseAuthorization()
        }
    }

    func searchPlaces(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }

        if SharedPlaceParser.findLink(trimmed) != nil || SharedPlaceParser.coordinate(trimmed) != nil {
            await searchSharedPlace(trimmed)
        } else {
            await searchByName(trimmed)
        }
    }

    /// Shared from Google Maps: starts at once when the link carries an exact point.
    /// A name or address can match several places, so those are listed for the user to pick.
    func searchSharedPlace(_ sharedText: String, startImmediately: Bool = false) async {
        let place = await SharedPlaceResolver().resolve(sharedText)
        if let coordinate = place.coordinate {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
            item.name = place.name ?? "分享的地點"
            errorMessage = nil
            if startImmediately {
                searchResults = []
                if await waitForLocation() {
                    await calculateRoute(to: item)
                }
                if isNavigating, activeDestination === item { return }
            }
            searchResults = [item]
        } else if let name = place.name {
            await searchByName(name)
            if searchResults.isEmpty, let query = place.query, query != name {
                await searchByName(query)
            }
        } else {
            errorMessage = "分享的內容裡找不到地點"
        }
    }

    /// A share can cold-start the app, before the first GPS fix arrives.
    private func waitForLocation() async -> Bool {
        for _ in 0..<50 {
            if (userLocation ?? locationManager.location) != nil { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        errorMessage = "還沒有定位，請確認已允許位置權限。"
        return false
    }

    private func searchByName(_ trimmed: String) async {
        if let found = await TomTomSearch.search(trimmed, near: userLocation?.coordinate), !found.isEmpty {
            searchResults = found
            errorMessage = nil
            return
        }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        if let loc = userLocation {
            request.region = MKCoordinateRegion(
                center: loc.coordinate,
                latitudinalMeters: 20_000,
                longitudinalMeters: 20_000
            )
        }

        do {
            let response = try await MKLocalSearch(request: request).start()
            searchResults = Array(response.mapItems.prefix(8))
            errorMessage = nil
        } catch {
            searchResults = []
            errorMessage = "搜尋失敗：\(error.localizedDescription)"
        }
    }

    func setTravelMode(_ mode: TravelMode) async {
        guard mode != travelMode else { return }
        travelMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "travel_mode")
        if isNavigating, let destination = activeDestination {
            await calculateRoute(to: destination)
        }
    }

    /// Drives the active route, or a looping demo route, at a fixed speed. Real GPS is ignored meanwhile.
    func startSimulation() {
        endSimulation()
        let isDemo = activeRoute.map { $0.polyline.pointCount < 2 } ?? true
        let route = isDemo ? Self.demoRoute(from: userLocation?.coordinate
            ?? CLLocationCoordinate2D(latitude: 25.0478, longitude: 121.5170)) : activeRoute!
        let points = (0..<route.polyline.pointCount).map { route.polyline.points()[$0].coordinate }

        activeRoute = route
        if isDemo { destinationName = "示範路線" }
        isSimulating = true
        isNavigating = true
        errorMessage = nil

        simulationTask = Task { [weak self] in
            let speedKmh = 20
            let tickSeconds = 1.2
            let stride = Double(speedKmh) / 3.6 * tickSeconds
            repeat {
                self?.stepIndex = 0
                self?.trackedTurn = nil
                var offset = 0.0
                for (from, to) in zip(points, points.dropFirst()) {
                    let length = CLLocation(latitude: from.latitude, longitude: from.longitude)
                        .distance(from: CLLocation(latitude: to.latitude, longitude: to.longitude))
                    while offset < length {
                        guard !Task.isCancelled, let self else { return }
                        let fraction = offset / length
                        self.publishSimulated(
                            CLLocationCoordinate2D(
                                latitude: from.latitude + (to.latitude - from.latitude) * fraction,
                                longitude: from.longitude + (to.longitude - from.longitude) * fraction
                            ),
                            heading: Self.bearing(from: from, to: to),
                            speedKmh: speedKmh
                        )
                        try? await Task.sleep(nanoseconds: UInt64(tickSeconds * 1_000_000_000))
                        offset += stride
                    }
                    offset -= length
                }
            } while isDemo && !Task.isCancelled
            guard !Task.isCancelled, let self, let last = points.last else { return }
            self.publishSimulated(last, heading: self.headingDegrees, speedKmh: 0)
            self.isSimulating = false
        }
    }

    private func loadRoadSigns() {
        roadSignsTask?.cancel()
        roadSigns = nil
        mapRoadsTask?.cancel()
        guard let route = activeRoute, route.polyline.pointCount >= 2 else {
            mapRoads = []
            return
        }
        // After a reroute the old streets stay until the new ones are here.
        mapRoadsTask = Task { [weak self] in
            guard let roads = await RoadSigns.loadRoads(along: route) else { return }
            guard !Task.isCancelled, let self, self.activeRoute === route else { return }
            self.mapRoads = roads
        }
        guard travelMode != .walk else { return }
        let motorcycle = travelMode == .motor
        roadSignsTask = Task { [weak self] in
            let signs = await RoadSigns.load(along: route, motorcycle: motorcycle)
            guard !Task.isCancelled, let self, self.activeRoute === route else { return }
            self.roadSigns = signs
        }
    }

    private func publishSimulated(_ coordinate: CLLocationCoordinate2D, heading: CLLocationDirection, speedKmh: Int) {
        let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let last = userLocation, last.distance(from: here) < 200 { tripMeters += last.distance(from: here) }
        userLocation = here
        headingDegrees = heading
        self.speedKmh = speedKmh
        updateCurrentStep()
    }

    private func endSimulation() {
        guard simulationTask != nil else { return }
        simulationTask?.cancel()
        simulationTask = nil
        isSimulating = false
        speedKmh = 0
        userLocation = locationManager.location
    }

    private static func bearing(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> CLLocationDirection {
        let lat1 = from.latitude * .pi / 180
        let lat2 = to.latitude * .pi / 180
        let dLon = (to.longitude - from.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Same synthetic staircase as the Android app: polyline turns match each maneuver.
    private static func demoRoute(from origin: CLLocationCoordinate2D) -> NavRoute {
        let legs: [(Double, Double, TurnManeuver, String)] = [
            (0.0012, 0, .turnRight, "示範一路"),
            (0.0012, 0.0012, .turnLeft, "示範二路"),
            (0.0024, 0.0012, .straight, "示範三路"),
            (0.0036, 0.0012, .turnLeft, "示範四路"),
            (0.0036, 0, .slightLeft, "示範五路"),
            (0.0026, -0.0008, .uTurn, "示範六路"),
            (0.0034, -0.0002, .arrive, "示範終點")
        ]
        var points = [origin]
        let steps = legs.map { leg -> NavRouteStep in
            let end = CLLocationCoordinate2D(latitude: origin.latitude + leg.0, longitude: origin.longitude + leg.1)
            points.append(end)
            return NavRouteStep(maneuver: leg.2, distance: 133, streetName: leg.3, endCoordinate: end)
        }
        return NavRoute(polyline: MKPolyline(coordinates: points, count: points.count), steps: steps)
    }

    func calculateRoute(to destination: MKMapItem) async {
        endSimulation()
        guard let origin = (userLocation ?? locationManager.location)?.coordinate else {
            errorMessage = "還沒有定位，請確認已允許位置權限。"
            return
        }

        routeRequestId += 1
        let requestId = routeRequestId
        do {
            let route = try await fetchRoute(from: origin, to: destination)
            guard requestId == routeRequestId else { return }
            activeDestination = destination
            activeRoute = route
            destinationName = destination.name ?? "目的地"
            offRouteStreak = 0
            lastRerouteDate = .distantPast
            stepIndex = Self.firstStepIndex(of: route)
            isNavigating = true
            isRerouting = false
            errorMessage = nil
            updateCurrentStep()
        } catch {
            guard requestId == routeRequestId else { return }
            errorMessage = "路線計算失敗：\(error.localizedDescription)"
        }
    }

    private func fetchRoute(from origin: CLLocationCoordinate2D, to destination: MKMapItem) async throws -> NavRoute {
        let target = destination.placemark.coordinate
        let name = destination.name ?? "目的地"
        if travelMode == .motor {
            return try await ValhallaRouter.route(from: origin, to: target, destinationName: name)
        }
        return try await OsrmRouter.route(from: origin, to: target, destinationName: name, mode: travelMode)
    }

    func stopNavigation() {
        arrivalTask?.cancel()
        arrivalTask = nil
        endSimulation()
        routeRequestId += 1
        isNavigating = false
        isRerouting = false
        activeDestination = nil
        activeRoute = nil
        currentStep = nil
        destinationName = ""
        offRouteStreak = 0
        lastRerouteDate = .distantPast
        stepIndex = 0
    }

    private func updateCurrentStep() {
        guard let route = activeRoute, !route.steps.isEmpty else {
            currentStep = nil
            return
        }

        if let here = userLocation, stepIndex < route.steps.count - 1 {
            let turn = location(of: route.steps[stepIndex])
            if isTurnPassed(turn, distance: here.distance(from: turn)) {
                stepIndex += 1
            }
        }

        let step = route.steps[min(stepIndex, route.steps.count - 1)]
        currentStep = NavStepInfo(
            maneuver: step.maneuver,
            distanceMeters: userLocation?.distance(from: location(of: step)) ?? step.distance,
            streetName: step.streetName
        )
        endSoonAfterArrival()
    }

    /// Nobody remembers to end a trip after parking, and an open trip keeps GPS and the band busy.
    private func endSoonAfterArrival() {
        guard hasArrived, !isSimulating, arrivalTask == nil else { return }
        arrivalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.arrivalTask = nil
            if self.isNavigating, self.hasArrived { self.stopNavigation() }
        }
    }

    private var hasArrived: Bool {
        guard let step = currentStep, step.maneuver == .arrive else { return false }
        return step.distanceMeters < 30
    }

    /// Where to draw the rider: on the route when close to it, and as far ahead as the band's picture
    /// will be old by the time it shows. Never past the next turn, and never off a GPS fix that strayed.
    func bandPosition(delay: TimeInterval) -> (coordinate: CLLocationCoordinate2D, heading: CLLocationDirection)? {
        guard let here = userLocation else { return nil }
        guard let route = activeRoute, let place = route.place(of: here.coordinate), place.offset <= 25 else {
            return (here.coordinate, headingDegrees)
        }
        let toTurn = max(0, (currentStep?.distanceMeters ?? 0) - 5)
        let ahead = min(Double(speedKmh) / 3.6 * delay, toTurn)
        guard let spot = route.point(at: place.along + ahead) else { return (here.coordinate, headingDegrees) }
        // Riding against the line means the route no longer fits, so do not pretend it does.
        let off = abs((spot.bearing - headingDegrees + 540).truncatingRemainder(dividingBy: 360) - 180)
        return off < 60 ? (spot.coordinate, spot.bearing) : (here.coordinate, headingDegrees)
    }

    /// Changes whenever the turns ahead do.
    var planKey: String {
        "\(activeRoute.map { ObjectIdentifier($0).hashValue } ?? 0)|\(stepIndex)"
    }

    /// The turns after the current one, each with the distance ridden to reach it from the turn before.
    func turnsAfterCurrent(_ count: Int) -> [NavStepInfo] {
        guard let steps = activeRoute?.steps else { return [] }
        return steps.indices.dropFirst(stepIndex + 1).prefix(count).map {
            NavStepInfo(maneuver: steps[$0].maneuver, distanceMeters: steps[$0 - 1].distance, streetName: steps[$0].streetName)
        }
    }

    private static func firstStepIndex(of route: NavRoute) -> Int {
        route.steps.count > 1 ? 1 : 0
    }

    private func location(of step: NavRouteStep) -> CLLocation {
        CLLocation(latitude: step.endCoordinate.latitude, longitude: step.endCoordinate.longitude)
    }

    /// Reached, or approached and now receding, so a GPS track that misses the turn point
    /// cannot leave the instruction stuck.
    private func isTurnPassed(_ turn: CLLocation, distance: CLLocationDistance) -> Bool {
        if trackedTurn.map({ $0.distance(from: turn) > 1 }) ?? true {
            trackedTurn = turn
            closestTurnMeters = .greatestFiniteMagnitude
        }
        closestTurnMeters = min(closestTurnMeters, distance)
        return distance < NavilConstants.turnReachedMeters
            || (closestTurnMeters < NavilConstants.turnNearbyMeters
                && distance > closestTurnMeters + NavilConstants.turnPassedMarginMeters)
    }

    private func maybeReroute(from location: CLLocation) {
        guard isNavigating,
              !isRerouting,
              let route = activeRoute,
              let dest = activeDestination,
              route.polyline.pointCount >= 2,
              location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= 40 else {
            return
        }

        let dist = Self.distanceToPolylineMeters(point: location.coordinate, polyline: route.polyline)
        if dist <= 45.0 {
            offRouteStreak = 0
            return
        }

        offRouteStreak += 1
        guard offRouteStreak >= 2, Date().timeIntervalSince(lastRerouteDate) >= 12.0 else {
            return
        }

        offRouteStreak = 0
        lastRerouteDate = Date()
        isRerouting = true
        let origin = location.coordinate

        Task { @MainActor in
            defer { isRerouting = false }
            let requestId = routeRequestId

            if let newRoute = try? await fetchRoute(from: origin, to: dest),
               requestId == routeRequestId,
               isNavigating,
               activeDestination === dest {
                activeRoute = newRoute
                stepIndex = Self.firstStepIndex(of: newRoute)
                offRouteStreak = 0
                updateCurrentStep()
            }
        }
    }

    private static func distanceToPolylineMeters(point: CLLocationCoordinate2D, polyline: MKPolyline) -> Double {
        let count = polyline.pointCount
        guard count > 0 else { return .infinity }
        let pts = polyline.points()
        let earthRadius = 6_371_000.0
        let cosLat = cos(point.latitude * .pi / 180.0)

        if count == 1 {
            let c = pts[0].coordinate
            let dx = (c.longitude - point.longitude) * (.pi / 180.0) * cosLat * earthRadius
            let dy = (c.latitude - point.latitude) * (.pi / 180.0) * earthRadius
            return hypot(dx, dy)
        }

        var minDist = Double.infinity
        for i in 0..<(count - 1) {
            let a = pts[i].coordinate
            let b = pts[i + 1].coordinate
            let ax = (a.longitude - point.longitude) * (.pi / 180.0) * cosLat * earthRadius
            let ay = (a.latitude - point.latitude) * (.pi / 180.0) * earthRadius
            let bx = (b.longitude - point.longitude) * (.pi / 180.0) * cosLat * earthRadius
            let by = (b.latitude - point.latitude) * (.pi / 180.0) * earthRadius

            let vx = bx - ax
            let vy = by - ay
            let lenSq = vx * vx + vy * vy
            let t: Double = lenSq > 1e-6 ? min(1.0, max(0.0, -(ax * vx + ay * vy) / lenSq)) : 0.0
            let dist = hypot(ax + t * vx, ay + t * vy)
            if dist < minDist {
                minDist = dist
            }
        }
        return minDist
    }
}

extension NavigationEngine: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            startUpdatesIfAuthorized()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            guard !isSimulating else { return }
            // Standing still, GPS drift would add up.
            if isNavigating, latest.speed >= 0.5, let last = userLocation {
                tripMeters += latest.distance(from: last)
            }
            userLocation = latest
            if errorMessage?.hasPrefix("GPS error") == true
                || errorMessage?.hasPrefix("沒有定位權限") == true
                || errorMessage?.hasPrefix("還沒有定位") == true {
                errorMessage = nil
            }
            let rawSpeed = max(0, latest.speed)
            speedKmh = Int((rawSpeed * 3.6).rounded())
            // Course is noise when barely moving, so keep the last one while stopped.
            let minSpeed = travelMode == .walk ? 0.8 : 1.5
            if latest.course >= 0 && latest.speed >= minSpeed {
                headingDegrees = latest.course
                hasCourse = true
            }
            if isNavigating {
                updateCurrentStep()
                maybeReroute(from: latest)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in
            guard !isSimulating else { return }
            // The compass follows the phone, which in a bag is not the direction of travel.
            let riding = isNavigating || UserDefaults.standard.bool(forKey: "hud_without_route")
            if riding && hasCourse { return }
            headingDegrees = heading
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError {
            switch clError.code {
            case .locationUnknown, .headingFailure:
                // Transient condition while CoreLocation acquires a GPS/compass fix.
                return
            case .denied:
                Task { @MainActor in
                    errorMessage = "沒有定位權限，請到 iPhone 設定 > 手環導航 > 位置開啟。"
                }
                return
            default:
                break
            }
        }
        Task { @MainActor in
            errorMessage = "GPS error: \(error.localizedDescription)"
        }
    }
}
