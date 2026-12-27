import SwiftUI

/// The meters as three bars, one under the other, with their names and figures always in
/// view. Clicking one unfolds it to say more.
struct MeterBars: View {
    let readings: [MeterReading]
    let open: Meter?
    /// The one a click goes to while the pointer has not moved, whatever is under it now.
    let clicked: Meter?
    /// How far each bar is unfolded, and how much room it needs then, on springs.
    let unfolded: [Double]
    let rooms: [Double]
    /// How round the black shape around them is.
    let corner: CGFloat
    let toggle: (Meter) -> Void

    /// How far down they go, with nothing unfolded.
    nonisolated static let height = CGFloat(Meter.allCases.count) * MeterRow.height
    /// From the edge of the black to the box around an open bar, the same on every side.
    nonisolated static let inset: CGFloat = 6
    /// The box reaches this far past its bar at both ends. That puts its words as far from the
    /// top and the bottom of it as from its sides, and leaves the next bar as far from it as
    /// the edge is.
    nonisolated static let overhang: CGFloat = 1
    /// What that leaves below the last bar, and above the first.
    nonisolated static let margin = inset + overhang

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Meter.allCases, id: \.self) { meter in
                MeterRow(meter: meter, reading: readings[meter.rawValue], isOpen: open == meter, isClicked: clicked.map { $0 == meter }, unfolded: unfolded[meter.rawValue],
                         room: rooms[meter.rawValue], corner: corner - Self.inset) { toggle(meter) }
            }
        }
    }
}

private struct MeterRow: View {
    nonisolated static let height: CGFloat = 20

    let meter: Meter
    let reading: MeterReading
    let isOpen: Bool
    let isClicked: Bool?
    let unfolded: Double
    let room: CGFloat
    let corner: CGFloat
    let toggle: () -> Void
    @State private var isUnderPointer = false
    private var isHovered: Bool { isClicked ?? isUnderPointer }

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(meter.name)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(isOpen || isHovered ? 0.95 : 0.6))
                        .frame(width: 42, alignment: .leading)
                    bar
                    Text(reading.percent)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(reading.share == nil ? 0.4 : 0.95))
                        .contentTransition(.numericText(value: reading.share ?? 0))
                        .frame(width: 31, alignment: .trailing)
                }
                .frame(height: Self.height)

                if unfolded > 0.01 {
                    MeterDetails(lines: reading.lines)
                        .frame(height: room, alignment: .top)
                        .opacity(smoothstep(unfolded, from: 0.3, to: 0.95))
                        .frame(height: room * unfolded, alignment: .top)
                        .clipped()
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 8)
            .background {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.white.opacity(isHovered ? 0.1 : isOpen ? 0.06 : 0))
                    .padding(.vertical, -MeterBars.overhang)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, MeterBars.inset)
        .onHover { isUnderPointer = $0 }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: reading.share)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .help(isOpen ? "Show less" : "Show more")
        .accessibilityLabel(meter.name)
        .accessibilityValue(reading.share == nil ? "Not known" : "\(reading.percent) used")
    }

    private var bar: some View {
        Capsule()
            .fill(reading.color.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    // Never narrower than it is tall, so a little still looks like some.
                    let share = reading.share ?? 0
                    Capsule().fill(reading.color.opacity(0.9))
                        .frame(width: share == 0 ? 0 : max(space.size.height, space.size.width * share))
                }
            }
            .frame(height: 4)
    }
}
