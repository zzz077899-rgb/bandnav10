import SwiftUI

/// What the band shows right now, laid out in the band's own 212 × 520 pixels and then scaled.
struct BandScreen: View {
    @EnvironmentObject private var navEngine: NavigationEngine
    @EnvironmentObject private var bleManager: MiBandBLEManager
    let width: CGFloat
    var mapImage: UIImage?

    private static let size = CGSize(width: 212, height: 520)
    private let card = Color(uiColor: .hex(0x18181B))
    private let mint = Color(uiColor: .hex(0xCCFBF1))

    var body: some View {
        let scale = width / Self.size.width
        ZStack(alignment: .top) {
            Color.black
            if let step = navEngine.currentStep, navEngine.isNavigating {
                riding(step)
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

    private var standby: some View {
        VStack(spacing: 0) {
            Image(systemName: "location.north.fill")
                .font(.system(size: 38, weight: .bold))
                .frame(width: 84, height: 84)
                .background(card, in: Circle())
            clock.font(.system(size: 64, weight: .bold)).padding(.top, 12)
            Text("手環導航").font(.system(size: 34, weight: .bold))
            Text("等待導航").font(.system(size: 28)).foregroundStyle(Color(white: 0.83)).padding(.top, 4)
        }
        .foregroundStyle(.white)
        .frame(maxHeight: .infinity)
    }

    private func riding(_ step: NavStepInfo) -> some View {
        ZStack(alignment: .top) {
            if let image = mapImage ?? bleManager.latestDarkMapImage {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 212, height: 372).clipped()
            }
            clock.font(.system(size: 24, weight: .bold))
                .frame(width: 100, height: 34)
                .background(.black.opacity(0.82), in: Capsule())
                .padding(.top, 16)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: step.maneuver.systemImageName)
                        .font(.system(size: 38, weight: .heavy))
                    Text(step.formattedDistance)
                        .font(.system(size: 37, weight: .bold))
                }
                .frame(height: 54)
                Text(step.streetName)
                    .font(.system(size: 27)).foregroundStyle(mint)
                    .lineLimit(1).frame(width: 190)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(navEngine.speedKmh)").font(.system(size: 31, weight: .bold))
                    Text("km/h").font(.system(size: 21, weight: .bold)).foregroundStyle(mint)
                }
                Spacer(minLength: 0)
            }
            .frame(width: 212, height: 176)
            .background(card, in: RoundedRectangle(cornerRadius: 32))
            .padding(.top, 344)
        }
        .foregroundStyle(.white)
    }
}
