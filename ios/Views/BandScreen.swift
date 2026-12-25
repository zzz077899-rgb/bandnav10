import SwiftUI

/// What the band shows right now, laid out in the band's own 212 × 520 pixels and then scaled.
struct BandScreen: View {
    @EnvironmentObject private var navEngine: NavigationEngine
    @EnvironmentObject private var bleManager: MiBandBLEManager
    let width: CGFloat
    var mapImage: UIImage?

    private static let size = CGSize(width: 212, height: 520)
    // Same colours as band-app/scripts/make_assets.py and index.ux.
    private let accent = Color(uiColor: .hex(0x7DB5A8))
    private let light = Color(uiColor: .hex(0xE4E7E8))
    private let grey = Color(uiColor: .hex(0xA9AFB8))
    private let turnGreen = Color(uiColor: .hex(0x1D4841))
    @AppStorage(BandLayout.key) private var layout = BandLayout.turn
    @State private var legKey = ""
    @State private var legStart = 1.0

    var body: some View {
        let scale = width / Self.size.width
        ZStack(alignment: .top) {
            Color.black
            if let step = navEngine.currentStep, navEngine.isNavigating {
                let hud = BandHud(navEngine, step: step)
                if hud.isArrived {
                    arrived(hud)
                } else if layout == .map {
                    miniMap(step, hud)
                } else if hud.isTurnNear {
                    turning(step, hud)
                } else {
                    riding(step, hud)
                }
            } else {
                standby
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 106, style: .circular))
        .padding(9)
        .background(Color(uiColor: .hex(0x0A0B0C)), in: RoundedRectangle(cornerRadius: 115, style: .circular))
        .overlay {
            RoundedRectangle(cornerRadius: 115, style: .circular)
                .strokeBorder(
                    LinearGradient(colors: [Color(white: 0.72), Color(white: 0.34), Color(white: 0.6)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 3
                )
        }
        .scaleEffect(scale)
        .frame(width: (Self.size.width + 18) * scale, height: (Self.size.height + 18) * scale)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(navEngine.isNavigating ? "手環正在顯示導航" : "手環待命中")
    }

    private var clock: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
    }

    private func digits(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold).width(.condensed)
    }

    private var standby: some View {
        VStack(spacing: 0) {
            Image(systemName: "location.north.fill")
                .font(.system(size: 38, weight: .bold)).foregroundStyle(accent)
                .padding(.top, 46)
            TimelineView(.everyMinute) { context in
                let time = Calendar.current.dateComponents([.hour, .minute], from: context.date)
                VStack(spacing: -34) {
                    Text(String(format: "%02d", time.hour ?? 0))
                    Text(String(format: "%02d", time.minute ?? 0)).foregroundStyle(accent)
                }
                .font(digits(144)).monospacedDigit()
            }
            Text("從手機分享\n路線就出發")
                .font(.system(size: 26, weight: .bold)).multilineTextAlignment(.center)
            Text("待命").font(.system(size: 22)).foregroundStyle(accent).padding(.top, 8)
        }
        .foregroundStyle(light)
    }

    private func distance(_ step: NavStepInfo, size: CGFloat, unit: Color) -> some View {
        let parts = step.formattedDistance.split(separator: " ")
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(parts.first ?? "").font(digits(size))
            Text(parts.last ?? "").font(digits(size * 0.42)).foregroundStyle(unit)
        }
    }

    private func speedRow(_ hud: BandHud, unit: Color) -> some View {
        let isOver = hud.limitKmh.map { navEngine.speedKmh > $0 } ?? false
        return HStack(spacing: 8) {
            if let limit = hud.limitKmh {
                Text("\(limit)").font(digits(27)).foregroundStyle(.black)
                    .frame(width: 46, height: 46)
                    .background(light, in: Circle())
                    .overlay(Circle().strokeBorder(Color(uiColor: .hex(0xC4554D)), lineWidth: 6))
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(navEngine.speedKmh)").font(digits(42))
                    .foregroundStyle(isOver ? Color(uiColor: .hex(0xE0906F)) : light)
                Text("km/h").font(digits(20)).foregroundStyle(unit)
            }
        }
        .frame(width: 212, height: 48)
    }

    private func street(_ step: NavStepInfo) -> some View {
        Text(step.streetName).font(.system(size: 27, weight: .bold)).lineLimit(1).frame(width: 180)
    }

    private func turning(_ step: NavStepInfo, _ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            turnGreen
            Image(systemName: step.maneuver.systemImageName)
                .font(.system(size: 124, weight: .heavy))
                .frame(width: 164, height: 164).padding(.top, 70)
            distance(step, size: 124, unit: light).frame(height: 96).padding(.top, 266)
            street(step).padding(.top, 378)
            speedRow(hud, unit: light).padding(.top, 424)
        }
        .foregroundStyle(light)
    }

    private func arrived(_ hud: BandHud) -> some View {
        VStack(spacing: 0) {
            Image(systemName: "mappin.circle.fill").font(.system(size: 104)).foregroundStyle(accent)
                .frame(height: 128).padding(.top, 72)
            Text("到了").font(.system(size: 60, weight: .bold)).padding(.top, 10)
            Text(hud.destination).font(.system(size: 26)).lineLimit(1).frame(width: 176)
            HStack(spacing: 0) {
                if let minutes = hud.minutes { stat("\(minutes)", "分鐘") }
                if let kilometres = hud.kilometres { stat(kilometres, "公里") }
            }
            .padding(.top, 20)
        }
        .foregroundStyle(light)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text(value).font(digits(42))
            Text(label).font(.system(size: 20)).foregroundStyle(grey)
        }
        .frame(width: 80)
    }

    private func riding(_ step: NavStepInfo, _ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            if let image = mapImage ?? bleManager.latestDarkMapImage {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 212, height: 190).clipped()
                    .padding(.top, 252)
            }
            rim(step)
            clock.font(digits(24)).foregroundStyle(grey).padding(.top, 20)
            Image(systemName: step.maneuver.systemImageName)
                .font(.system(size: 68, weight: .heavy)).foregroundStyle(accent)
                .frame(width: 92, height: 92).padding(.top, 50)
            distance(step, size: 84, unit: grey).frame(height: 64).padding(.top, 148)
            street(step).padding(.top, 218)
            hazardPill(hud).padding(.top, 260)
            speedRow(hud, unit: grey).padding(.top, 426)
            if let eta = hud.eta {
                Text("\(eta) 到").font(.system(size: 20)).foregroundStyle(grey).padding(.top, 476)
            }
        }
        .foregroundStyle(light)
    }

    @ViewBuilder private func hazardPill(_ hud: BandHud) -> some View {
        if let hazard = hud.hazard, let hazardIn = hud.hazardIn {
            HStack(spacing: 6) {
                Image(systemName: hazard == .camera ? "camera.fill" : "light.beacon.max.fill")
                    .foregroundStyle(Color(uiColor: .hex(0xD9A35B)))
                Text(hazardIn).fontWeight(.bold)
            }
            .font(.system(size: 22))
            .padding(.horizontal, 12).frame(height: 36)
            .background(Color(uiColor: .hex(0x17191C)), in: Capsule())
        }
    }

    private func miniMap(_ step: NavStepInfo, _ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            if let image = mapImage ?? bleManager.latestDarkMapImage {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 212, height: 350).clipped()
            }
            (hud.isTurnNear ? turnGreen : Color.black)
                .frame(width: 212, height: 186).padding(.top, 334)
            hazardPill(hud).padding(.top, 22)
            HStack(spacing: 8) {
                Image(systemName: step.maneuver.systemImageName)
                    .font(.system(size: 42, weight: .heavy))
                    .foregroundStyle(hud.isTurnNear ? light : accent)
                distance(step, size: 78, unit: hud.isTurnNear ? light : grey)
            }
            .frame(height: 64).padding(.top, 340)
            street(step).padding(.top, 407)
            speedRow(hud, unit: light).padding(.top, 442)
        }
        .foregroundStyle(light)
    }

    /// Fills clockwise from the top as the next turn gets closer.
    private func rim(_ step: NavStepInfo) -> some View {
        let key = "\(step.maneuver.velaKey)|\(step.streetName)"
        let done = key == legKey ? 1 - step.distanceMeters / max(legStart, step.distanceMeters, 1) : 0
        return ZStack {
            BandRim().stroke(Color(uiColor: .hex(0x23262B)), lineWidth: 6)
            BandRim().trim(from: 0, to: done).stroke(accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
        }
        .frame(width: 212, height: 520)
        .onChange(of: key, initial: true) {
            legKey = key
            legStart = step.distanceMeters
        }
        .onChange(of: step.distanceMeters) {
            if step.distanceMeters > legStart { legStart = step.distanceMeters }
        }
    }
}

/// The band's edge, starting at the top and running clockwise.
private struct BandRim: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: 5, dy: 5)
        let radius = r.width / 2
        var path = Path()
        path.move(to: CGPoint(x: r.midX, y: r.minY))
        path.addArc(center: CGPoint(x: r.midX, y: r.minY + radius), radius: radius,
                    startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        path.addArc(center: CGPoint(x: r.midX, y: r.maxY - radius), radius: radius,
                    startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        path.addArc(center: CGPoint(x: r.midX, y: r.minY + radius), radius: radius,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        return path
    }
}
