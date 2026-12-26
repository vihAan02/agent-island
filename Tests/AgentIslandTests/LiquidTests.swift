import SwiftUI
import Testing

@testable import AgentIsland

/// The notch, the circles, and the card have rigid edges. Liquid joins them only while
/// one of them moves.
@Suite("Rigid edges, liquid in motion")
@MainActor
struct LiquidTests {
    /// A 14-inch MacBook Pro, whose notch starts half way between two points.
    private let geometry = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                         notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), form: .realNotch)
    private let start = Date()
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func island(_ sessions: Int) -> IslandModel {
        let model = IslandModel(settings: IslandSettings())
        model.geometry = geometry
        model.handle((0..<sessions).map { .hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "s\($0)")) }, now: start)
        return model
    }

    private func shape(_ model: IslandModel, at now: Date) -> LiquidShape {
        let circles = IslandLayout.circles(of: model, at: now)
        return LiquidShape(geometry: geometry, circles: circles, card: CardFrame(of: model, circles: circles, at: now))
    }

    @Test("The window sits on whole points, and the notch inside it exactly on the real one")
    func notchIsWhereItIs() {
        #expect(geometry.panelFrame.minX == geometry.panelFrame.minX.rounded())
        #expect(geometry.panelFrame.width == geometry.panelFrame.width.rounded())
        #expect(geometry.panelFrame.minX + geometry.islandRect.minX == 663.5)
        let bounds = geometry.outline().boundingRect
        #expect(abs(bounds.maxY - 32) < 0.1, "level with the bottom of the notch")
        #expect(abs(bounds.minX + geometry.panelFrame.minX - 656.69) < 0.01, "its flare, as macOS has it")
        #expect(abs(bounds.midX - geometry.islandRect.midX) < 0.01)
    }

    @Test("Nothing flows once everyone is in place, even with every place taken and a card open")
    func restIsRigid() {
        let model = island(8)
        #expect(!shape(model, at: at(0.12)).necks.isEmpty, "they pull out of the notch as liquid")
        #expect(shape(model, at: at(3)).circles.count == 8)
        #expect(shape(model, at: at(3)).necks.isEmpty)

        model.expand(model.bubbles[0].id, now: at(3))
        #expect(!shape(model, at: at(3.05)).necks.isEmpty, "the card pours out of its circle")
        #expect(shape(model, at: at(6)).card != nil)
        #expect(shape(model, at: at(6)).necks.isEmpty)
    }

    @Test("A circle flows into what it is dragged up against, and lets go again")
    func dragFlows() {
        let model = island(2)
        let circle = model.bubbles[0], from = circle.motion.restingPlace
        model.pressBegan(on: circle.id, at: from, now: at(3))
        #expect(shape(model, at: at(3)).necks.isEmpty)
        let wall = CGPoint(x: from.x < geometry.islandRect.midX ? geometry.islandRect.minX - 10 : geometry.islandRect.maxX + 10, y: from.y)
        model.pressMoved(to: wall, now: at(3.1))
        #expect(!shape(model, at: at(3.1)).necks.isEmpty)
        model.pressEnded(at: wall, now: at(3.2))
        #expect(shape(model, at: at(6)).necks.isEmpty)
    }

    @Test("Circles that make room together do not run into each other")
    func neighboursSlideApart() {
        let model = island(2)
        model.handle([.hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: "late"))], now: at(3))
        let layouts = IslandLayout.circles(of: model, at: at(3.1))
        let sliding = layouts.filter { !$0.id.hasSuffix("late") }
        #expect(sliding.count == 2 && sliding[0].travel > 0)
        #expect(sliding[0].fluidity(with: sliding[1]) < 0.02)
    }

    @Test("Even at its most liquid, black only spreads into the gap between two bodies")
    func spreadsOnlyIntoTheGap() throws {
        let wall = geometry.islandRect.minX
        var circle = CircleLayout(session: AgentSession(id: "s", kind: .claude, now: start), side: .left, rank: 0,
                                  center: CGPoint(x: wall - 18, y: 16), diameter: 28, progress: 1, swell: 1)
        circle.travel = 1
        let liquid = LiquidShape(geometry: geometry, circles: [circle], card: nil)
        try #require(liquid.necks.count == 1)
        var rigid = liquid
        rigid.necks = []

        let (wet, dry) = (try pixels(liquid), try pixels(rigid))
        var added = 0
        for y in 0..<wet.height {
            for x in 0..<wet.width where wet.alpha(x, y) > dry.alpha(x, y) + 8 {
                added += 1
                let point = CGPoint(x: Double(x) / 2, y: Double(y) / 2)
                #expect(point.x > circle.center.x && point.x < wall + 8 && point.y < 32, "spilled at \(point)")
            }
        }
        #expect(added > 20, "there is a neck at all")
    }

    /// How thick the neck of a real Dynamic Island was, as a share of its round circle, with
    /// the circle this far out. Read off the same recording as the springs in `MotionTests`.
    @Test("The neck thins as the Dynamic Island's does, and snaps as the circle arrives",
          arguments: [(0.88, 0.73), (0.91, 0.64), (0.93, 0.55), (0.945, 0.44), (0.96, 0.33), (0.975, 0.18), (0.99, 0), (1, 0)])
    func neckThinsAsRecorded(progress: Double, share: Double) throws {
        let from = geometry.slotOrigin(side: .left), to = geometry.slotCenter(side: .left, rank: 0)
        let circle = CircleLayout(session: AgentSession(id: "s", kind: .claude, now: start), side: .left, rank: 0,
                                  center: CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y),
                                  diameter: geometry.circleDiameter, progress: progress, swell: 1)
        let picture = try pixels(LiquidShape(geometry: geometry, circles: [circle], card: nil))
        // The thinnest black between the middle of the circle and the notch.
        let columns = Int(circle.center.x * 2)..<Int(geometry.islandRect.minX * 2)
        let thinnest = columns.map { x in (16..<picture.height).count { picture.alpha(x, $0) > 127 } }.min() ?? 0
        #expect(abs(Double(thinnest) / 2 / circle.diameter - share) < 0.15, "\(Double(thinnest) / 2) points")
    }

    @Test("Carried past the notch, the island leaves it whole, and only ever adds black between the two",
          arguments: [610.0, 640, 665, 690, 715, 756, 800, 830, 860, 900])
    func passesTheNotch(x: Double) throws {
        let notch = geometry.covering(CGRect(x: 0, y: 0, width: 1512, height: 982)), real = notch.islandRect
        var joined = 0
        for y in stride(from: 16.0, through: 76, by: 6) {
            let island = CGRect(x: x - 65, y: y - 16, width: 130, height: 32)
            let shape = LiquidShape(geometry: notch, circles: [], card: nil, flight: FlightFrame(rect: island, notch: notch))
            guard !shape.necks.isEmpty else { continue }
            joined += 1
            let drawn = try pixels(shape), bodies = raster([notch.outline(), NotchGeometry.pill(island)], in: shape.frame)
            try #require(drawn.width == bodies.width && drawn.height == bodies.height)
            // What is not as the two bodies on their own have it.
            var holes: [CGPoint] = [], added: [CGPoint] = []
            for row in stride(from: 0, to: drawn.height, by: 2) {
                for column in stride(from: 0, to: drawn.width, by: 2) {
                    let now = drawn.alpha(column, row), was = bodies.alpha(column, row)
                    guard abs(now - was) > 60 else { continue }
                    let point = CGPoint(x: shape.frame.minX + Double(column) / 2, y: shape.frame.minY + Double(row) / 2)
                    if now < was { holes.append(point) } else { added.append(point) }
                }
            }
            #expect(holes.isEmpty, "with the island at \(x), \(y)")
            // The soft edge of the island itself aside.
            let gap = island.insetBy(dx: -16, dy: -16).intersection(real.insetBy(dx: -16, dy: -16)), edge = island.insetBy(dx: -1, dy: -1)
            let spilled = added.filter { !gap.contains($0) && !edge.contains($0) }
            #expect(spilled.isEmpty, "with the island at \(x), \(y)")
        }
        #expect(joined > 4)
    }

    /// Shapes on their own, as `LiquidLayer` would have them.
    private func raster(_ paths: [Path], in frame: CGRect) -> Pixels {
        let (width, height) = (Int(frame.width * 2), Int(frame.height * 2))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.translateBy(x: 0, y: CGFloat(height))
        context?.scaleBy(x: 2, y: -2)
        context?.translateBy(x: -frame.minX, y: -frame.minY)
        for path in paths {
            context?.addPath(path.cgPath)
            context?.fillPath()
        }
        return Pixels(width: width, height: height, bytes: bytes)
    }

    private struct Pixels {
        var width: Int, height: Int, bytes: [UInt8]
        func alpha(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 3]) }
    }

    private func pixels(_ shape: LiquidShape) throws -> Pixels {
        let renderer = ImageRenderer(content: LiquidLayer(shape: shape).offset(x: -shape.frame.minX, y: -shape.frame.minY))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Pixels(width: image.width, height: image.height, bytes: bytes)
    }
}
