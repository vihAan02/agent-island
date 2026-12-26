import SwiftUI
import Testing

@testable import AgentIsland

/// On a display that was plugged in, the island is a pill that floats free of the edge.
@Suite("The island on other displays")
@MainActor
struct PillTests {
    private func screen(menuBar: CGFloat, notch: CGRect? = nil, isBuiltIn: Bool) -> IslandScreen {
        let frame = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
        return IslandScreen(frame: frame, visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: 1920, height: 1080 - menuBar), notch: notch, isBuiltIn: isBuiltIn)
    }

    @Test("Only the Mac's own display has a notch, drawn if it has to be")
    func forms() {
        #expect(NotchGeometry(on: screen(menuBar: 24, isBuiltIn: false)).form == .pill)
        #expect(NotchGeometry(on: screen(menuBar: 24, isBuiltIn: true)).form == .drawnNotch)
        let notch = CGRect(x: 663.5, y: 0, width: 185, height: 32)
        let real = NotchGeometry(on: screen(menuBar: 32, notch: notch, isBuiltIn: true))
        #expect(real.form == .realNotch && real.islandRect.size == notch.size)
        #expect(real.panelFrame.minX - -1920 + real.islandRect.minX == 663.5, "exactly on the real one")
    }

    /// 24 points is the menu bar of a display with no notch, 0 one that hides, and 37 a tall one.
    @Test("The pill floats just clear of the edge, as thick whatever the menu bar, and its circles are smaller", arguments: [0.0, 24, 30, 37, 50])
    func pill(menuBar: Double) {
        let geometry = NotchGeometry(on: screen(menuBar: menuBar, isBuiltIn: false)), island = geometry.islandRect
        let bar = menuBar > 0 ? menuBar : NSStatusBar.system.thickness
        #expect(island.height == 36 && geometry.circleDiameter == 28)
        #expect(island.minY == 3 || island.minY > 3 && island.midY == bar / 2, "in the middle of a menu bar with room for it")
        #expect(island.maxY <= max(bar, 39))
        #expect(abs(geometry.panelFrame.minX + island.midX - -960) <= 0.5, "in the middle of its own display")
        #expect(geometry.panelFrame.maxY == 1180)
        #expect(geometry.slotCenter(side: .left, rank: 0).y == island.midY)

        let path = geometry.outline()
        #expect(path.boundingRect == island, "no flare up to the edge")
        #expect(!path.contains(CGPoint(x: island.minX + 1, y: island.minY + 1)) && path.contains(CGPoint(x: island.midX, y: island.minY + 1)))
        #expect(geometry.outline(hanging: 40).boundingRect.height == island.height + 40)
    }

    @Test("A circle comes out of the pill as liquid, and nothing joins it to the edge of the screen")
    func emerges() {
        let start = Date(), geometry = NotchGeometry(on: screen(menuBar: 30, isBuiltIn: false))
        let model = IslandModel(settings: IslandSettings())
        model.geometry = geometry
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "a"))], now: start)
        func shape(_ time: Double) -> LiquidShape {
            let now = start.addingTimeInterval(time), circles = IslandLayout.circles(of: model, at: now)
            return LiquidShape(geometry: geometry, circles: circles, card: nil)
        }
        let hidden = CGRect(origin: geometry.slotOrigin(side: .left), size: .zero).insetBy(dx: -geometry.circleDiameter / 2, dy: -geometry.circleDiameter / 2)
        #expect(geometry.islandRect.contains(hidden), "it starts out of sight")
        #expect(!shape(0.12).necks.isEmpty)
        #expect(shape(0.12).necks.flatMap(\.bodies).allSatisfy { $0.boundingRect.minY >= 0 })
        #expect(shape(3).necks.isEmpty)
    }
}
