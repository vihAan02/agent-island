import SwiftUI

/// The icon in the menu bar, which also tells whether the Mac is being kept awake.
enum MenuIcon: String, CaseIterable, Identifiable {
    case circles, cup, bolt, moon, eye, own

    var id: Self { self }

    var title: String {
        switch self {
        case .circles: "Circles"
        case .cup: "Cup"
        case .bolt: "Bolt"
        case .moon: "Moon and Sun"
        case .eye: "Eye"
        case .own: "Your Own Image"
        }
    }

    /// Nil for an image of the user's own.
    func symbol(isAwake: Bool) -> String? {
        switch self {
        case .circles: isAwake ? "circle.grid.2x1.fill" : "circle.grid.2x1.left.filled"
        case .cup: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer"
        case .bolt: isAwake ? "bolt.fill" : "bolt"
        case .moon: isAwake ? "sun.max.fill" : "moon.zzz"
        case .eye: isAwake ? "eye.fill" : "eye.slash"
        case .own: nil
        }
    }

    static let ownPath = IslandPaths.supportDirectory + "/menu-icon.png"
    private static let height = 18.0, widest = 54.0

    /// Keeps a small copy, so that the original can go. False if it is not an image.
    static func keep(_ url: URL, at path: String = ownPath) -> Bool {
        // Twice the size it is shown at, for a sharp display.
        guard let image = NSImage(contentsOf: url), let small = fit(image, scale: 2) else { return false }
        IslandPaths.ensureDirectory((path as NSString).deletingLastPathComponent)
        return (try? small.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }

    private static func fit(_ image: NSImage, scale: Double) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let ratio = min(height / image.size.height, widest / image.size.width) * scale
        let width = max(1, Int((image.size.width * ratio).rounded())), height = max(1, Int((image.size.height * ratio).rounded()))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        return bitmap.representation(using: .png, properties: [:])
    }

    /// The user's own image as the menu bar shows it: fainter while the Mac may sleep.
    static func own(isAwake: Bool, isPlain: Bool, at path: String = ownPath) -> NSImage? {
        guard let image = NSImage(contentsOfFile: path), let pixels = image.representations.first else { return nil }
        let size = NSSize(width: pixels.pixelsWide / 2, height: pixels.pixelsHigh / 2)
        let shown = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: isAwake ? 1 : 0.45)
            return true
        }
        shown.isTemplate = isPlain
        return shown
    }
}

struct MenuIconLabel: View {
    let model: IslandModel

    var body: some View {
        let settings = model.settings, isAwake = model.awake.verdict.isHolding
        Group {
            if settings.menuIcon == .own, let image = MenuIcon.own(isAwake: isAwake, isPlain: settings.menuIconIsPlain) {
                Label { Text("Agent Island") } icon: { Image(nsImage: image) }
            } else {
                Label("Agent Island", systemImage: settings.menuIcon.symbol(isAwake: isAwake) ?? MenuIcon.circles.symbol(isAwake: isAwake) ?? "circle")
            }
        }
        .id(settings.menuIconVersion)
    }
}
