import SwiftUI

/// The meters as three small rings in a row. Clicking one unrolls it into a bar, with more
/// to say underneath. The other two move aside.
struct MeterRings: View {
    let readings: [MeterReading]
    let open: Meter?
    let width: CGFloat
    /// How far each ring is unrolled, and how much room it needs then, on springs.
    let unfolded: [Double]
    let rooms: [Double]
    let toggle: (Meter) -> Void

    private nonisolated static let ring: CGFloat = 24
    private nonisolated static let top: CGFloat = 2
    /// Around the row, and between its parts once one of them is a bar.
    private nonisolated static let margin: CGFloat = 8

    /// How far down the row goes, with nothing unrolled, and what is left below it.
    nonisolated static let height = top + ring
    nonisolated static let bottom: CGFloat = 9

    /// Where each ring is, or the bar it has become, in a notch this wide.
    nonisolated static func places(width: CGFloat, unfolded: [Double]) -> [CGRect] {
        let bar = width - 2 * margin - 2 * (ring + margin)
        let widths = unfolded.map { ring + (bar - ring) * $0 }
        let gap = 20 + (margin - 20) * min(1, unfolded.reduce(0, +))
        var x = (width - widths.reduce(0, +) - gap * CGFloat(widths.count - 1)) / 2
        return widths.map { width in
            defer { x += width + gap }
            return CGRect(x: x, y: top, width: width, height: ring)
        }
    }

    var body: some View {
        let places = Self.places(width: width, unfolded: unfolded)
        ZStack(alignment: .topLeading) {
            ForEach(Meter.allCases, id: \.self) { meter in
                let reading = readings[meter.rawValue], place = places[meter.rawValue], unfolded = unfolded[meter.rawValue]
                if unfolded > 0.01 {
                    MeterDetails(lines: reading.lines)
                        .padding(.top, 6)
                        .frame(width: width - 2 * Self.margin, height: rooms[meter.rawValue], alignment: .top)
                        .contentShape(Rectangle())
                        .onTapGesture { toggle(meter) }
                        .allowsHitTesting(open == meter)
                        .opacity(smoothstep(unfolded, from: 0.5, to: 1))
                        .offset(x: Self.margin, y: place.maxY)
                }
                MeterRing(meter: meter, reading: reading, isOpen: open == meter, size: place.size, unrolled: unfolded) { toggle(meter) }
                    .offset(x: place.minX - MeterRing.reach, y: place.minY - MeterRing.reach)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct MeterRing: View {
    /// It takes clicks this far around itself.
    static let reach: CGFloat = 4

    let meter: Meter
    let reading: MeterReading
    let isOpen: Bool
    let size: CGSize
    let unrolled: Double
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: toggle) {
            ZStack(alignment: .topLeading) {
                line.stroke(reading.color.opacity(isHovered ? 0.35 : 0.2), style: stroke)
                if let share = reading.share, share > 0 {
                    line.trim(from: 0, to: share).stroke(reading.color.opacity(0.9), style: stroke)
                }
                Text(meter.letter)
                    .font(.system(size: size.height * 0.44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(reading.share == nil ? 0.4 : 0.95))
                    .frame(width: size.height, height: size.height)
                    .opacity(1 - smoothstep(unrolled, from: 0, to: 0.15))
                HStack(spacing: 4) {
                    Text(meter.name)
                        .foregroundStyle(.white.opacity(isHovered ? 0.95 : 0.75))
                    Spacer(minLength: 0)
                    Text(reading.percent)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white.opacity(reading.share == nil ? 0.4 : 0.95))
                        .contentTransition(.numericText(value: reading.share ?? 0))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: size.width)
                .opacity(smoothstep(unrolled, from: 0.5, to: 1))
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .padding(Self.reach)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: reading.share)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .help(isOpen ? "Show less" : "\(meter.name): \(reading.share == nil ? "not known" : "\(reading.percent) used")")
        .accessibilityLabel(meter.name)
        .accessibilityValue(reading.share == nil ? "Not known" : "\(reading.percent) used")
    }

    private var line: MeterLine { MeterLine(unrolled: unrolled) }
    private var stroke: StrokeStyle { StrokeStyle(lineWidth: 3 + min(1, unrolled), lineCap: .round) }
}

/// A ring that starts at the top, and unrolls to the right into a straight line along the
/// bottom, the way tape comes off a roll.
struct MeterLine: Shape {
    var unrolled: Double

    func path(in rect: CGRect) -> Path {
        let t = min(max(unrolled, 0), 1), radius = rect.height / 2 - 2
        let from = CGPoint(x: rect.minX + rect.height / 2, y: rect.midY - radius), to = CGPoint(x: rect.minX + 2, y: rect.maxY - 2)
        let start = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
        let end = CGPoint(x: start.x + max(0, rect.width - 4) * t, y: start.y)
        return Path { path in
            path.move(to: start)
            if t > 0 { path.addLine(to: end) }
            guard t < 1 else { return }
            path.addArc(center: CGPoint(x: end.x, y: end.y + radius), radius: radius,
                        startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * (1 - t)), clockwise: false)
        }
    }
}
