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
    private let grey = Color(uiColor: .hex(0xB3B9C1))
    private let turnGreen = Color(uiColor: .hex(0x1D4841))
    private let card = Color(uiColor: .hex(0x262B2F))
    /// The same four pages as the band, swiped the same way. This one turns on its own.
    @AppStorage("band_preview_page") private var page = 1
    private static let pages = 4

    var body: some View {
        let scale = width / Self.size.width
        ZStack(alignment: .top) {
            Color.black
            if let step = navEngine.currentStep, navEngine.isNavigating {
                let hud = BandHud(navEngine, step: step)
                if hud.isArrived {
                    arrived(hud)
                } else if hud.isTurnNear, page != 3 {
                    turning(step, hud)
                } else {
                    pageView(step, hud)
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

    private func pageView(_ step: NavStepInfo, _ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            switch page {
            case 0: overview(hud)
            case 2: nextTurn(step, hud)
            case 3: list(step)
            default: map(step, hud)
            }
            VStack(spacing: 4) {
                ForEach(0..<Self.pages, id: \.self) { i in
                    Capsule().fill(i == page ? light : Color(uiColor: .hex(0x7A818A)))
                        .frame(width: 6, height: i == page ? 16 : 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 6).padding(.top, 238)
        }
        .foregroundStyle(light)
        .frame(width: 212, height: 520, alignment: .top)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
            page = max(0, min(Self.pages - 1, page + (drag.translation.height < 0 ? 1 : -1)))
        })
    }

    @ViewBuilder private var cards: some View {
        UnevenRoundedRectangle(topLeadingRadius: 98, bottomLeadingRadius: 32, bottomTrailingRadius: 32, topTrailingRadius: 98)
            .fill(card).frame(width: 196, height: 184).padding(.top, 8)
        // Round like the foot of the screen, cut off where the card starts.
        RoundedRectangle(cornerRadius: 98).fill(card).frame(width: 196, height: 196)
            .frame(height: 108, alignment: .bottom)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32))
            .padding(.top, 404)
    }

    @ViewBuilder private func picture(_ image: UIImage?, height: CGFloat, top: CGFloat) -> some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: 212, height: height).clipped()
                .padding(.top, top)
        }
    }

    private func map(_ step: NavStepInfo, _ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            picture(mapImage ?? bleManager.latestDarkMapImage, height: 260, top: 168)
            cards
            Image(systemName: step.maneuver.systemImageName)
                .font(.system(size: 46, weight: .heavy)).foregroundStyle(accent)
                .frame(width: 62, height: 62).padding(.top, 18)
            distance(step, size: 66, unit: grey).frame(height: 52).padding(.top, 88)
            Text(step.streetName).font(.system(size: 25, weight: .bold)).lineLimit(1)
                .frame(width: 176).padding(.top, 146)
            hazardPill(hud).padding(.top, 198)
            speedRow(hud, unit: grey).padding(.top, 411)
            if let eta = hud.eta {
                Text("\(eta) 抵達").font(.system(size: 21)).foregroundStyle(grey).padding(.top, 460)
            }
        }
    }

    private func nextTurn(_ step: NavStepInfo, _ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            if let eta = hud.eta {
                Text("\(eta) 抵達").font(.system(size: 21)).foregroundStyle(grey).padding(.top, 26)
            }
            Image(systemName: step.maneuver.systemImageName)
                .font(.system(size: 112, weight: .heavy)).foregroundStyle(accent)
                .frame(width: 150, height: 150).padding(.top, 56)
            distance(step, size: 104, unit: grey).frame(height: 84).padding(.top, 216)
            street(step).padding(.top, 310)
            Group {
                if hud.hazard == .camera {
                    hazardPill(hud)
                } else if let next = navEngine.turnsAfterCurrent(1).first {
                    HStack(spacing: 8) {
                        Text("接著").font(.system(size: 21, weight: .bold))
                        Image(systemName: next.maneuver.systemImageName)
                            .font(.system(size: 26, weight: .heavy)).foregroundStyle(accent)
                        Text(next.formattedDistance).font(.system(size: 24, weight: .bold))
                    }
                    .padding(.horizontal, 16).frame(height: 54)
                    .background(card, in: Capsule())
                }
            }
            .frame(height: 54).padding(.top, 364)
            speedRow(hud, unit: grey).padding(.top, 429)
        }
    }

    private func list(_ step: NavStepInfo) -> some View {
        VStack(spacing: 6) {
            Text("接下來").font(.system(size: 24, weight: .bold)).frame(height: 38)
            row(step, isNow: true)
            ForEach(navEngine.turnsAfterCurrent(2)) { row($0, isNow: false) }
            Spacer(minLength: 0)
        }
        .padding(.top, 28)
        .frame(height: 520)
        .overlay(alignment: .top) {
            Text("結束").font(.system(size: 26, weight: .bold))
                .foregroundStyle(Color(uiColor: .hex(0xF3DAD8)))
                .frame(width: 144, height: 64)
                .background(Color(uiColor: .hex(0x5A2A27)), in: Capsule())
                .padding(.top, 364)
        }
    }

    private func row(_ step: NavStepInfo, isNow: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: step.maneuver.systemImageName)
                .font(.system(size: 30, weight: .heavy)).foregroundStyle(isNow ? light : accent)
                .frame(width: 42)
            VStack(alignment: .leading, spacing: 0) {
                Text(step.formattedDistance).font(.system(size: 29, weight: .bold))
                Text(step.streetName).font(.system(size: 19)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(width: 186, height: 88)
        .background(isNow ? turnGreen : card, in: RoundedRectangle(cornerRadius: 28))
    }

    private func overview(_ hud: BandHud) -> some View {
        ZStack(alignment: .top) {
            picture(bleManager.latestOverviewImage, height: 280, top: 144)
            cards
            if let minutes = hud.minutesLeft, let kilometres = hud.kilometresLeft, let eta = hud.eta {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(minutes)").font(digits(66))
                    Text("分鐘").font(.system(size: 24, weight: .bold)).foregroundStyle(grey)
                }
                .frame(height: 52).padding(.top, 50)
                Text("\(kilometres) 公里").font(.system(size: 26, weight: .bold)).padding(.top, 114)
                Text(eta).font(.system(size: 38, weight: .bold)).padding(.top, 412)
            }
            Text("抵達\(navEngine.destinationName)").font(.system(size: 20)).foregroundStyle(grey)
                .lineLimit(1).frame(width: 132).padding(.top, 461)
        }
    }
}
