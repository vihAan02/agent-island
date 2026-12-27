import SwiftUI

/// The island at a side of the screen: the three meters as rings, one above the other.
/// Clicking one opens the island into bars with their names and figures, and that one says
/// more. Clicking it again closes the island.
struct SideMeters: View {
    let model: IslandModel
    let meters: MetersFrame

    private nonisolated static let inset: CGFloat = 4, ring = NotchGeometry.thickness - 2 * inset, gap: CGFloat = 8

    /// How long the island is with the rings in it. The outer two sit in its round ends.
    nonisolated static let length = CGFloat(Meter.allCases.count) * (ring + gap) - gap + 2 * inset
    /// The open island, which always has one meter saying more, and needs this much room for it.
    nonisolated static func openSize(room: CGFloat) -> CGSize { CGSize(width: 185, height: MeterBars.height + room + 2 * MeterBars.margin) }
    /// That with the most any of them has to say.
    nonisolated static let largestSize = openSize(room: MeterDetails.height(lines: MeterReading.mostLines))

    /// The one a click this far down the island is on.
    nonisolated static func meter(at y: CGFloat) -> Meter {
        Meter(rawValue: min(max(Int((y - inset + gap / 2) / (ring + gap)), 0), Meter.allCases.count - 1))!
    }

    var body: some View {
        MeterReadings(model: model, session: model.islandSession) { readings in
            ZStack {
                VStack(spacing: Self.gap - 2 * MeterRing.reach) {
                    ForEach(Meter.allCases, id: \.self) { meter in
                        MeterRing(meter: meter, reading: readings[meter.rawValue], isOpen: false, size: CGSize(width: Self.ring, height: Self.ring), unrolled: 0) {
                            model.toggleMeter(meter)
                        }
                    }
                }
                .opacity(meters.ringClarity)
                .blur(radius: 4 * (1 - meters.ringClarity))
                .allowsHitTesting(model.openMeter == nil)

                if meters.clarity > 0 {
                    MeterBars(readings: readings, open: model.openMeter, clicked: model.openedAt == nil ? nil : model.openMeter, unfolded: meters.unfolded, rooms: meters.rooms, corner: model.geometry.openCorner) { model.toggleMeter($0) }
                        .padding(.vertical, MeterBars.margin)
                        .frame(width: meters.full.width, height: meters.full.height, alignment: .top)
                        // The words grow with the island, so they always fit inside it.
                        .scaleEffect(min(meters.visible.width / meters.full.width, meters.visible.height / meters.full.height))
                        .opacity(meters.clarity)
                        .blur(radius: 6 * (1 - meters.clarity))
                        .allowsHitTesting(model.openMeter != nil)
                }
            }
            .frame(width: meters.visible.width, height: meters.visible.height)
            .clipShape(NotchGeometry.pill(CGRect(origin: .zero, size: meters.visible.size)))
        }
    }
}
