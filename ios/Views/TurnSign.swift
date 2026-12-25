import SwiftUI

/// The next turn, drawn as a Taiwanese guide sign: green plate, white inset border.
struct TurnSign: View {
    let step: NavStepInfo
    let isRerouting: Bool

    private var distance: (value: String, unit: String) {
        let parts = step.formattedDistance.split(separator: " ")
        guard parts.count == 2 else { return (step.formattedDistance, "") }
        return (String(parts[0]), parts[1] == "km" ? "公里" : "公尺")
    }

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: step.maneuver.systemImageName)
                .font(.system(size: 50, weight: .heavy))
                .frame(width: 66)
                .contentTransition(.symbolEffect(.replace))

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(distance.value)
                        .font(.sign(54, weight: .heavy))
                        .contentTransition(.numericText(countsDown: true))
                    Text(distance.unit)
                        .font(.title3.weight(.semibold))
                }
                Text(isRerouting ? "重新規劃路線" : step.streetName)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(.white, lineWidth: 2.5)
        }
        .padding(5)
        .background(Color.signGreen, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .animation(.snappy(duration: 0.25), value: step.formattedDistance)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.formattedDistance)後，\(step.maneuver.spokenName)，\(step.streetName)")
    }
}

extension TurnManeuver {
    var spokenName: String {
        switch self {
        case .straight: return "直行"
        case .turnLeft: return "左轉"
        case .turnRight: return "右轉"
        case .slightLeft: return "靠左"
        case .slightRight: return "靠右"
        case .uTurn: return "迴轉"
        case .arrive: return "抵達"
        }
    }
}
