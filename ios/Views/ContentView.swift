import SwiftUI

enum NavilTab: Hashable {
    case home
    case navigation
    case settings
}

struct ContentView: View {
    @AppStorage(NavilPalette.darkModeKey) private var appDarkMode: Bool = false
    @EnvironmentObject private var navEngine: NavigationEngine
    @State private var selectedTab: NavilTab = .home

    var body: some View {
        TabView(selection: $selectedTab) {
            BandHomeTabView { tab in
                selectedTab = tab
            }
            .tag(NavilTab.home)
            .tabItem {
                Label("手環", systemImage: "applewatch.radiowaves.left.and.right")
            }

            NavigationTabView()
                .tag(NavilTab.navigation)
                .tabItem {
                    Label("導航", systemImage: "map.fill")
                }

            BandSetupTabView()
                .tag(NavilTab.settings)
                .tabItem {
                    Label("設定", systemImage: "gearshape.fill")
                }
        }
        .tint(NavilPalette(isDark: false).teal)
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
}
