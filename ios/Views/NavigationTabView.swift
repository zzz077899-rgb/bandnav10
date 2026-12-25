import SwiftUI
import MapKit

struct NavigationTabView: View {
    @EnvironmentObject private var navEngine: NavigationEngine
    @EnvironmentObject private var bleManager: MiBandBLEManager

    @State private var query = ""
    @State private var isSearching = false
    @State private var mapHeading: CLLocationDirection = 0
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @FocusState private var searchFocused: Bool

    var body: some View {
        map
            .safeAreaInset(edge: .top, spacing: 0) { topPanel }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomPanel }
            .onChange(of: navEngine.isNavigating) { _, navigating in
                query = navigating ? navEngine.destinationName : ""
                withAnimation(.smooth) {
                    camera = navigating
                        ? .userLocation(followsHeading: true, fallback: .automatic)
                        : .userLocation(fallback: .automatic)
                }
            }
            .onChange(of: navEngine.userLocation) { _, location in
                // The map follows the real GPS by itself, but not a simulated ride.
                guard navEngine.isSimulating, let location else { return }
                withAnimation(.linear(duration: 1.1)) {
                    camera = .camera(MapCamera(
                        centerCoordinate: location.coordinate, distance: 900,
                        heading: navEngine.headingDegrees, pitch: 0
                    ))
                }
            }
            .sensoryFeedback(.success, trigger: navEngine.isNavigating) { _, now in now }
    }

    // MARK: - Map

    private var map: some View {
        Map(position: $camera) {
            if navEngine.isSimulating, let here = navEngine.userLocation?.coordinate {
                Annotation("", coordinate: here) { riderPuck }
            } else {
                UserAnnotation()
            }
            if let route = navEngine.activeRoute {
                MapPolyline(route.polyline)
                    .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
                MapPolyline(route.polyline)
                    .stroke(Color.signGreen, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                if let end = route.steps.last?.endCoordinate {
                    Marker(navEngine.destinationName, systemImage: "flag.checkered", coordinate: end)
                        .tint(Color.laneYellow)
                }
                if let here = navEngine.userLocation?.coordinate {
                    ForEach(route.turnArrows(from: here)) { arrow in
                        Annotation("", coordinate: arrow.shaft[arrow.shaft.count - 1]) {
                            Image(systemName: "arrowtriangle.up.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.5), radius: 1)
                                .rotationEffect(.degrees(arrow.bearing - mapHeading))
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .including([.publicTransport, .fuelStation, .parking])))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        // Arrowheads are screen views, so they counter the map's rotation.
        .onMapCameraChange(frequency: .continuous) { mapHeading = $0.camera.heading }
    }

    private var riderPuck: some View {
        Image(systemName: "location.north.fill")
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Color.signGreen)
            .frame(width: 38, height: 38)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
            .rotationEffect(.degrees(navEngine.headingDegrees - mapHeading))
    }

    // MARK: - Top

    private var topPanel: some View {
        VStack(spacing: 10) {
            if navEngine.isNavigating, let step = navEngine.currentStep {
                TurnSign(step: step, isRerouting: navEngine.isRerouting)
                if !bleManager.isAuthenticated { bandStatus }
            } else {
                searchPanel
            }
            if let error = navEngine.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var searchPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.signTint)
                TextField("要去哪裡？", text: $query)
                    .font(.title3)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit(search)
                if isSearching {
                    ProgressView()
                } else if !query.isEmpty {
                    Button {
                        query = ""
                        navEngine.searchResults = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.quiet)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("清除")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, query.isEmpty ? 16 : 4)
            .frame(minHeight: 58)

            if navEngine.searchResults.isEmpty {
                Divider().overlay(Color.hairline)
                bandStatus
            } else {
                results
            }
        }
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }

    private var results: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(navEngine.searchResults, id: \.self) { item in
                    Divider().overlay(Color.hairline).padding(.leading, 16)
                    Button { start(item) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name ?? "未命名").font(.headline).foregroundStyle(Color.ink)
                                if let address = item.placemark.title {
                                    Text(address).font(.subheadline).foregroundStyle(Color.quiet).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            if let away = distance(to: item) {
                                Text(away).font(.sign(17, weight: .semibold)).foregroundStyle(Color.signTint)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 330)
        .fixedSize(horizontal: false, vertical: navEngine.searchResults.count < 5)
    }

    private var bandStatus: some View {
        Button { bleManager.connectDirectly(userInitiated: true) } label: {
            HStack(spacing: 9) {
                Image(systemName: bleManager.isAuthenticated ? "checkmark.circle.fill" : "applewatch.slash")
                    .foregroundStyle(bleManager.isAuthenticated ? Color.signTint : Color.warning)
                Text(bleManager.connectionStatus).foregroundStyle(Color.ink)
                Spacer()
                if !bleManager.isAuthenticated {
                    Text("連線").fontWeight(.semibold).foregroundStyle(Color.signTint)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .background(navEngine.isNavigating ? Color.panel : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(bleManager.isAuthenticated)
    }

    // MARK: - Bottom

    private var bottomPanel: some View {
        VStack(spacing: 16) {
            if navEngine.isNavigating {
                tripFigures
                HStack(spacing: 10) {
                    modeMenu
                    if !navEngine.isSimulating {
                        Button("模擬行駛") { navEngine.startSimulation() }.buttonStyle(QuietButtonStyle())
                    }
                    Button("結束導航") { navEngine.stopNavigation() }
                        .buttonStyle(MainButtonStyle(fill: .laneYellow, label: .black))
                }
            } else {
                modePicker
                HStack(alignment: .center, spacing: 12) {
                    Text("在 Google 地圖按「分享」，選「手環導航」，就會直接出發。")
                        .font(.subheadline)
                        .foregroundStyle(Color.quiet)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("看示範") { navEngine.startSimulation() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.signTint)
                        .frame(minHeight: 44)
                }
            }
        }
        .padding(16)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous)
                .fill(Color.panel)
                .shadow(color: .black.opacity(0.14), radius: 14, y: -4)
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(TravelMode.allCases) { mode in
                let selected = navEngine.travelMode == mode
                Button { Task { await navEngine.setTravelMode(mode) } } label: {
                    Label(mode.label, systemImage: mode.symbolName)
                        .font(.subheadline.weight(selected ? .bold : .medium))
                        .foregroundStyle(selected ? .white : Color.ink)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(selected ? Color.signGreen : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .sensoryFeedback(.selection, trigger: navEngine.travelMode)
    }

    private var modeMenu: some View {
        Menu {
            ForEach(TravelMode.allCases) { mode in
                Button { Task { await navEngine.setTravelMode(mode) } } label: {
                    Label(mode.label, systemImage: mode.symbolName)
                }
            }
        } label: {
            Image(systemName: navEngine.travelMode.symbolName)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.ink)
                .frame(width: 54, height: 54)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityLabel("交通方式：\(navEngine.travelMode.label)")
    }

    private var tripFigures: some View {
        let left = navEngine.userLocation.flatMap { navEngine.activeRoute?.remaining(from: $0.coordinate) }
        let arrival = left.flatMap { $0.seconds > 0 ? Date().addingTimeInterval($0.seconds) : nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                figure(arrival.map { $0.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) } ?? "–", "抵達")
                Spacer()
                figure(left.map { Self.short($0.metres).value } ?? "–", left.map { Self.short($0.metres).unit } ?? "")
                Spacer()
                figure("\(navEngine.speedKmh)", "km/h")
            }
            Text(navEngine.isSimulating ? "模擬行駛中，前往\(navEngine.destinationName)" : "前往\(navEngine.destinationName)")
                .font(.subheadline)
                .foregroundStyle(Color.quiet)
                .lineLimit(1)
        }
    }

    private func figure(_ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.sign(36)).foregroundStyle(Color.ink)
            Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(Color.quiet)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func search() {
        searchFocused = false
        Task {
            isSearching = true
            await navEngine.searchPlaces(query: query)
            isSearching = false
        }
    }

    private func start(_ item: MKMapItem) {
        Task {
            navEngine.searchResults = []
            isSearching = true
            await navEngine.calculateRoute(to: item)
            isSearching = false
        }
    }

    private func distance(to item: MKMapItem) -> String? {
        guard let here = navEngine.userLocation, let there = item.placemark.location else { return nil }
        let short = Self.short(here.distance(from: there))
        return "\(short.value) \(short.unit)"
    }

    private static func short(_ metres: CLLocationDistance) -> (value: String, unit: String) {
        metres >= 1000 ? (String(format: "%.1f", metres / 1000), "公里") : ("\(Int((metres / 10).rounded()) * 10)", "公尺")
    }
}
