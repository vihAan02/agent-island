import SwiftUI

/// What comes down out of the notch while a card is open: how much of the plan's five hours
/// and week is used, and how much of the agent's context. They are rings or bars, whichever
/// the settings ask for.
struct NotchMeters: View {
    let model: IslandModel
    let session: AgentSession
    let style: MeterStyle
    let width: CGFloat
    /// How far each one is unfolded, on springs.
    let unfolded: [Double]

    private nonisolated static let bottom: CGFloat = 9

    nonisolated static func height(_ style: MeterStyle, unfolded: [Double]) -> CGFloat {
        (style == .rings ? MeterRings.height : MeterBars.height) + bottom + MeterDetails.height * max(0, unfolded.reduce(0, +))
    }

    var body: some View {
        // The time left runs down while nothing else changes.
        TimelineView(.periodic(from: .now, by: 20)) { timeline in
            let readings = Meter.allCases.map { MeterReading($0, session: session, limits: model.limits[session.kind], now: timeline.date) }
            switch style {
            case .rings: MeterRings(readings: readings, open: model.openMeter, width: width, unfolded: unfolded) { model.toggleMeter($0) }
            case .bars: MeterBars(readings: readings, open: model.openMeter, unfolded: unfolded) { model.toggleMeter($0) }
            }
        }
    }
}

/// What a meter says once it is unfolded.
struct MeterDetails: View {
    nonisolated static let height: CGFloat = 46

    let lines: [MeterReading.Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 4) {
                    Text(line.text).foregroundStyle(line.isWarning ? IslandStyle.question : .white.opacity(index == 0 ? 0.8 : 0.5))
                    Spacer(minLength: 2)
                    if let trailing = line.trailing { Text(trailing).foregroundStyle(.white.opacity(0.5)) }
                }
            }
        }
        .font(.system(size: 9.5).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
}

extension MeterReading {
    /// Plain until it is worth a look. How full the meter is says the same without color.
    var color: Color {
        switch share ?? 0 {
        case 0.9...: IslandStyle.error
        case 0.75...: IslandStyle.question
        default: .white
        }
    }
}
