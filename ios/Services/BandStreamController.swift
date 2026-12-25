import Combine
import CoreLocation
import UIKit

/// App-wide band streaming loop, mirroring `startAppScopedBandStream()` on Android:
/// route navigation, then "free ride" speedometer, otherwise standby.
@MainActor
final class BandStreamController {
    private let navEngine: NavigationEngine
    private let bleManager: MiBandBLEManager

    private var tripObserver: AnyCancellable?
    private var idleSince: Date?
    private var wasStreaming = false
    private var mapSent = false
    private var lastShortVibrateKey: String?
    private var lastLongVibrateKey: String?
    private var lastMapLocation: CLLocation?
    private var lastMapDate: Date = .distantPast
    private var lastMapLayout: MapFrameRenderer.Layout?
    private var lastMapRoadCount = 0
    private var lastMapHeading: CLLocationDirection = 0
    private var lastMapManeuver: String = ""
    private var lastMapRouteId: ObjectIdentifier?
    private var lastPlanKey = ""
    private var lastPlanDate: Date = .distantPast
    private var lastOverviewRouteId: ObjectIdentifier?
    private var lastOverviewLocation: CLLocation?
    private var lastOverviewHadNoRoads = false
    private var lastOverviewDate: Date = .distantPast

    init(navEngine: NavigationEngine, bleManager: MiBandBLEManager) {
        self.navEngine = navEngine
        self.bleManager = bleManager
        bleManager.onEndPressed = { [weak navEngine] in navEngine?.stopNavigation() }
        // One connection attempt when a trip starts, and a real disconnect the moment it ends.
        tripObserver = navEngine.$isNavigating.removeDuplicates().dropFirst().sink { [weak bleManager] navigating in
            Task { @MainActor in
                if navigating { bleManager?.connectDirectly() } else { bleManager?.endSession() }
            }
        }
    }

    private var orientation: String {
        UserDefaults.standard.string(forKey: "band_orientation") ?? "portrait"
    }

    /// What the next map has to fit; a change calls for a new one at once.
    private var mapLayout: MapFrameRenderer.Layout {
        if orientation == "landscape" { return .landscape }
        return .portrait
    }

    func run() async {
        while !Task.isCancelled {
            mapSent = false
            await tick()
            // An upload already filled this interval, so refresh the HUD right away.
            if !mapSent {
                try? await Task.sleep(nanoseconds: NavilConstants.streamIntervalNanoseconds)
            }
        }
    }

    private func tick() async {
        guard !bleManager.isInstallingRpk else { return }
        releaseIfIdle()

        let freeRide = UserDefaults.standard.bool(forKey: "hud_without_route")
            && navEngine.userLocation != nil
            && bleManager.isAuthenticated

        if navEngine.isNavigating, navEngine.currentStep != nil {
            await streamNavigation()
        } else if freeRide {
            await launchBandAppIfNeeded()
            bleManager.sendNavVector(
                speedKmh: navEngine.speedKmh,
                distance: "\(navEngine.speedKmh) km/h",
                street: "Free ride",
                maneuver: "STRAIGHT",
                vibrate: false,
                orientation: orientation
            )
        } else {
            enterStandby()
        }
    }

    /// Connected by hand and then forgotten: hand the band back to Mi Fitness.
    private func releaseIfIdle() {
        let inUse = navEngine.isNavigating || UserDefaults.standard.bool(forKey: "hud_without_route")
        guard bleManager.isAuthenticated, !inUse else {
            idleSince = nil
            return
        }
        let since = idleSince ?? Date()
        idleSince = since
        if Date().timeIntervalSince(since) > 120 {
            idleSince = nil
            bleManager.appendLog("2 分鐘沒有使用，自動放開手環")
            bleManager.endSession()
        }
    }

    private func streamNavigation() async {
        guard bleManager.isAuthenticated else {
            // The band may have closed the app meanwhile, so open it again once the user reconnects.
            wasStreaming = false
            lastPlanKey = ""
            lastOverviewRouteId = nil
            return
        }
        await launchBandAppIfNeeded()
        // Navigation may have been stopped while the band app was opening.
        guard navEngine.isNavigating, let step = navEngine.currentStep else { return }
        let mode = vibrateMode(for: step)
        // The HUD goes first so it never waits on a map upload, which takes over a second and is
        // skipped while the repeating buzz needs every tick.
        bleManager.sendNavVector(
            speedKmh: navEngine.speedKmh,
            distance: step.formattedDistance,
            street: step.streetName,
            maneuver: step.maneuver.velaKey,
            vibrate: mode != nil,
            vibrateMode: mode,
            orientation: orientation,
            extras: BandHud(navEngine, step: step).message
        )
        sendPlanIfNeeded()
        if mode != "long" {
            await sendDarkMapIfNeeded()
            if !mapSent { await sendOverviewIfNeeded(step) }
        }
    }

    private func sendPlanIfNeeded() {
        let key = navEngine.planKey
        guard key != lastPlanKey || Date().timeIntervalSince(lastPlanDate) >= NavilConstants.planRefreshInterval else { return }
        lastPlanKey = key
        lastPlanDate = Date()
        bleManager.sendPlan(destination: navEngine.destinationName, next: navEngine.turnsAfterCurrent(2))
    }

    private func sendOverviewIfNeeded(_ step: NavStepInfo) async {
        guard orientation == "portrait", let route = navEngine.activeRoute, let here = navEngine.userLocation,
              bleManager.isAuthenticated, !bleManager.isInstallingRpk else { return }
        let isNew = lastOverviewRouteId != ObjectIdentifier(route) || (lastOverviewHadNoRoads && !navEngine.mapRoads.isEmpty)
        let moved = lastOverviewLocation.map { here.distance(from: $0) } ?? .infinity
        guard isNew || (moved >= NavilConstants.overviewRefreshMeters
            && Date().timeIntervalSince(lastOverviewDate) >= NavilConstants.overviewRefreshInterval) else { return }
        guard step.distanceMeters > NavilConstants.overviewQuietMeters || navEngine.speedKmh == 0 else { return }

        lastOverviewRouteId = ObjectIdentifier(route)
        lastOverviewLocation = here
        lastOverviewDate = Date()
        lastOverviewHadNoRoads = navEngine.mapRoads.isEmpty
        if let jpeg = MapFrameRenderer.renderOverview(route: route, roads: navEngine.mapRoads, rider: here.coordinate) {
            bleManager.latestOverviewImage = UIImage(data: jpeg)
            await bleManager.sendNavFrame(jpegData: jpeg, kind: "ov")
            mapSent = true
        }
    }

    private func launchBandAppIfNeeded() async {
        // Without a fingerprint the launch is a no-op, so retry on a later tick.
        guard !wasStreaming, bleManager.appFingerprints[NavilConstants.bandPackage] != nil else { return }
        bleManager.launchBandApp()
        wasStreaming = true
        try? await Task.sleep(nanoseconds: 650_000_000)
    }

    private func enterStandby() {
        if wasStreaming {
            bleManager.sendNavIdle()
        }
        wasStreaming = false
        lastShortVibrateKey = nil
        lastLongVibrateKey = nil
        lastMapLocation = nil
        lastMapDate = .distantPast
        lastMapLayout = nil
        lastMapHeading = 0
        lastMapManeuver = ""
        lastMapRouteId = nil
        lastPlanKey = ""
        lastOverviewRouteId = nil
        lastOverviewLocation = nil
        lastOverviewDate = .distantPast
    }

    /// Short buzz once at 50 m, then a long buzz on every tick at 30 m until the turn is passed.
    /// Repeating pauses while stopped. Arrival buzzes long only once, since the rider stays there.
    private func vibrateMode(for step: NavStepInfo) -> String? {
        let key = "\(step.maneuver.velaKey)_\(step.streetName)"
        let lead = Double(navEngine.speedKmh) / 3.6 * NavilConstants.vibrateLeadSeconds
        let cueMeters = step.distanceMeters - lead
        if cueMeters > NavilConstants.vibrateRearmMeters {
            lastShortVibrateKey = nil
            lastLongVibrateKey = nil
        }
        if cueMeters <= NavilConstants.vibrateLongMeters {
            lastShortVibrateKey = key
            if step.maneuver != .arrive {
                // GPS drift reports 1-2 km/h while standing still.
                return navEngine.speedKmh >= NavilConstants.vibrateRepeatMinSpeedKmh ? "long" : nil
            }
            if lastLongVibrateKey == key { return nil }
            lastLongVibrateKey = key
            return "long"
        }
        if cueMeters <= NavilConstants.vibrateShortMeters && lastShortVibrateKey != key {
            lastShortVibrateKey = key
            return "short"
        }
        return nil
    }

    private func sendDarkMapIfNeeded() async {
        guard let loc = navEngine.userLocation, bleManager.isAuthenticated, !bleManager.isInstallingRpk else { return }
        let moved = lastMapLocation.map { loc.distance(from: $0) } ?? 999
        let elapsed = Date().timeIntervalSince(lastMapDate)
        let heading = navEngine.headingDegrees
        let maneuver = navEngine.currentStep?.maneuver.velaKey ?? ""
        let route = navEngine.activeRoute
        let routeId = route.map { ObjectIdentifier($0) }
        let layout = mapLayout
        let headingDelta = abs(((heading - lastMapHeading + 540).truncatingRemainder(dividingBy: 360)) - 180)
        guard lastMapLocation == nil
            || lastMapRouteId != routeId
            || lastMapManeuver != maneuver
            || headingDelta >= NavilConstants.mapRefreshHeadingDegrees
            || moved >= NavilConstants.mapRefreshMeters
            || elapsed >= NavilConstants.mapRefreshInterval
            || lastMapRoadCount != navEngine.mapRoads.count
            || lastMapLayout != layout else { return }

        lastMapLocation = loc
        lastMapDate = Date()
        lastMapLayout = layout
        lastMapRoadCount = navEngine.mapRoads.count
        lastMapHeading = heading
        lastMapManeuver = maneuver
        lastMapRouteId = routeId

        // Every chunk takes its time on the air, so aim the picture at when it will be seen.
        guard let position = navEngine.bandPosition(delay: NavilConstants.mapDelaySeconds) else { return }
        if let jpeg = MapFrameRenderer.renderSegment(
            center: position.coordinate,
            headingDegrees: position.heading,
            route: route,
            roads: navEngine.mapRoads,
            layout: layout
        ) {
            bleManager.latestDarkMapImage = UIImage(data: jpeg)
            await bleManager.sendNavFrame(jpegData: jpeg)
            mapSent = true
        }
    }
}
