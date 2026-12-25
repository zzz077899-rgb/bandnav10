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
    private var cues = TurnCues()
    private var lastMapLocation: CLLocation?
    private var lastMapDate: Date = .distantPast
    private var lastMapOrientation: String = ""
    private var lastMapHeading: CLLocationDirection = 0
    private var lastMapManeuver: String = ""
    private var lastMapRouteId: ObjectIdentifier?

    init(navEngine: NavigationEngine, bleManager: MiBandBLEManager) {
        self.navEngine = navEngine
        self.bleManager = bleManager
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
            return
        }
        await launchBandAppIfNeeded()
        // Navigation may have been stopped while the band app was opening.
        guard navEngine.isNavigating, let step = navEngine.currentStep else { return }
        let mode = buzz(for: step)
        // Near a turn the band shows only a big arrow, so no map upload can hold up a cue.
        let near = step.distanceMeters <= TurnCues.bigArrowMetres(metresPerSecond)
        bleManager.sendNavVector(
            speedKmh: navEngine.speedKmh,
            distance: step.formattedDistance,
            street: step.streetName,
            maneuver: step.maneuver.velaKey,
            vibrate: mode != nil,
            vibrateMode: mode,
            orientation: orientation,
            near: near
        )
        if !near || orientation == "landscape" {
            await sendDarkMapIfNeeded()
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
        cues.reset()
        lastMapLocation = nil
        lastMapDate = .distantPast
        lastMapOrientation = ""
        lastMapHeading = 0
        lastMapManeuver = ""
        lastMapRouteId = nil
    }

    private var metresPerSecond: Double {
        // GPS drift reports 1-2 km/h while standing still.
        navEngine.speedKmh >= 3 ? Double(navEngine.speedKmh) / 3.6 : 0
    }

    private func buzz(for step: NavStepInfo) -> String? {
        guard let pattern = step.maneuver.buzz, let route = navEngine.activeRoute else { return nil }
        let turn = "\(ObjectIdentifier(route).hashValue)-\(step.index)"
        return cues.shouldBuzz(turn: turn, metres: step.distanceMeters, mps: metresPerSecond) ? pattern : nil
    }

    private func sendDarkMapIfNeeded() async {
        guard let loc = navEngine.userLocation, bleManager.isAuthenticated, !bleManager.isInstallingRpk else { return }
        let moved = lastMapLocation.map { loc.distance(from: $0) } ?? 999
        let elapsed = Date().timeIntervalSince(lastMapDate)
        let heading = navEngine.headingDegrees
        let maneuver = navEngine.currentStep?.maneuver.velaKey ?? ""
        let route = navEngine.activeRoute
        let routeId = route.map { ObjectIdentifier($0) }
        let headingDelta = abs(((heading - lastMapHeading + 540).truncatingRemainder(dividingBy: 360)) - 180)
        guard lastMapLocation == nil
            || lastMapRouteId != routeId
            || lastMapManeuver != maneuver
            || headingDelta >= NavilConstants.mapRefreshHeadingDegrees
            || moved >= NavilConstants.mapRefreshMeters
            || elapsed >= NavilConstants.mapRefreshInterval
            || lastMapOrientation != orientation else { return }

        lastMapLocation = loc
        lastMapDate = Date()
        lastMapOrientation = orientation
        lastMapHeading = heading
        lastMapManeuver = maneuver
        lastMapRouteId = routeId
        let isLandscape = orientation == "landscape"

        if let jpeg = await MapFrameRenderer.renderDarkSegmentMap(
            center: loc.coordinate,
            headingDegrees: heading,
            route: route,
            landscape: isLandscape
        ) {
            bleManager.latestDarkMapImage = UIImage(data: jpeg)
            await bleManager.sendNavFrame(jpegData: jpeg)
            mapSent = true
        }
    }
}
