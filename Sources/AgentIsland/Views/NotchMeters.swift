import SwiftUI

/// What comes down out of the notch while a card is open: how much of the plan's five hours
/// and week is used, and how much of the agent's context. They are rings or bars, whichever
/// the settings ask for.
struct NotchMeters: View {
    let model: IslandModel
    let session: AgentSession
    let style: MeterStyle
    let width: CGFloat
    /// How far each one is unfolded, and how much room it needs then, on springs.
    let unfolded: [Double]
    let rooms: [Double]

    nonisolated static func height(_ style: MeterStyle, unfolded: [Double], rooms: [Double]) -> CGFloat {
        (style == .rings ? MeterRings.height + MeterRings.bottom : MeterBars.overhang + MeterBars.height + MeterBars.margin)
            + max(0, zip(unfolded, rooms).map(*).reduce(0, +))
    }

    var body: some View {
        MeterReadings(model: model, session: session) { readings in
            switch style {
            case .rings: MeterRings(readings: readings, open: model.openMeter, width: width, unfolded: unfolded, rooms: rooms) { model.toggleMeter($0) }
            case .bars:
                MeterBars(readings: readings, open: model.openMeter, clicked: model.openedAt == nil ? nil : model.openMeter, unfolded: unfolded, rooms: rooms, corner: model.geometry.openCorner) { model.toggleMeter($0) }
                    .padding(.top, MeterBars.overhang)
            }
        }
    }
}

/// Reads the meters again now and then: the time left runs down while nothing else changes.
struct MeterReadings<Content: View>: View {
    let model: IslandModel
    let session: AgentSession
    @ViewBuilder let content: ([MeterReading]) -> Content

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { _ in
            // As it is now, and not at the last tick: the model makes room by the same clock.
            let readings = MeterReading.all(session: session, limits: model.limits[session.kind], now: Date())
            content(readings)
                .onChange(of: readings.map(\.lines.count)) { model.rebuild() }
        }
    }
}

/// What a meter says once it is unfolded.
struct MeterDetails: View {
    private nonisolated static let line: CGFloat = 13

    /// How much room that many lines need, with a little around them.
    nonisolated static func height(lines: Int) -> CGFloat { CGFloat(lines) * line + 4 }

    let lines: [MeterReading.Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 4) {
                    Text(line.text).foregroundStyle(line.isWarning ? IslandStyle.question : .white.opacity(index == 0 ? 0.8 : 0.5))
                    Spacer(minLength: 2)
                    if let trailing = line.trailing { Text(trailing).foregroundStyle(.white.opacity(0.5)) }
                }
                .frame(height: Self.line)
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
