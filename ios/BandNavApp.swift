import SwiftUI
import MapKit

@main
struct BandNavApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var navEngine = NavigationEngine()
    @StateObject private var bleManager = MiBandBLEManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(navEngine)
                .environmentObject(bleManager)
                .onAppear {
                    navEngine.requestLocationPermission()
                }
                .onChange(of: scenePhase) { _, phase in
                    // .inactive is transient (notification shade, app switcher), so ignore it.
                    if phase != .inactive {
                        navEngine.setForeground(phase == .active)
                    }
                    if phase == .background, !navEngine.isNavigating,
                       !UserDefaults.standard.bool(forKey: "hud_without_route") {
                        bleManager.endSession()
                    }
                }
                #if DEBUG
                .task { await prepareScreenshot() }
                #endif
                .task {
                    await BandStreamController(navEngine: navEngine, bleManager: bleManager).run()
                }
        }
    }

    #if DEBUG
    /// Launch arguments for simulator screenshots: -shotTab band -shotRide YES -shotBand YES
    private func prepareScreenshot() async {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "shotBand") { bleManager.pretendConnected() }
        guard defaults.bool(forKey: "shotRide") else { return }
        for _ in 0..<50 where navEngine.userLocation == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
        let target = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 25.0521, longitude: 121.5331)))
        target.name = "松江南京站"
        await navEngine.calculateRoute(to: target)
        navEngine.startSimulation()
    }
    #endif
}
