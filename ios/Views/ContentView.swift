import SwiftUI

enum NavilTab: String, Hashable {
    case navigation, band, settings
}

struct ContentView: View {
    @AppStorage(AppSettings.darkModeKey) private var appDarkMode = false
    @EnvironmentObject private var navEngine: NavigationEngine
    @State private var selectedTab: NavilTab = ContentView.firstTab

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationTabView()
                .tag(NavilTab.navigation)
                .tabItem { Label("導航", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }

            BandHomeTabView()
                .tag(NavilTab.band)
                .tabItem { Label("手環", systemImage: "applewatch.side.right") }

            BandSetupTabView()
                .tag(NavilTab.settings)
                .tabItem { Label("設定", systemImage: "gearshape.fill") }
        }
        .tint(.signTint)
        .preferredColorScheme(appDarkMode ? .dark : .light)
        // Sent by the share extension: navil://share?text=...
        .onOpenURL { url in
            guard url.scheme == "navil", url.host == "share",
                  let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                      .queryItems?.first(where: { $0.name == "text" })?.value
            else { return }
            selectedTab = .navigation
            Task { await navEngine.searchSharedPlace(text, startImmediately: true) }
        }
    }

    private static var firstTab: NavilTab {
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "shotTab"), let tab = NavilTab(rawValue: name) { return tab }
        #endif
        return .navigation
    }
}
