import CoreGraphics
import Foundation
import Observation

/// The pets on offer, and the frames of the one being drawn, loaded off the main
/// thread and kept no bigger than they are drawn.
@MainActor
@Observable
final class PetStore {
    static let shared = PetStore()

    /// Every pet the user can pick. Empty until `loadIDs`, or without the Codex app.
    private(set) var ids: [String] = []
    /// Still pictures for the picker. Nil once looked for and not found.
    private(set) var previews: [String: CGImage?] = [:]

    @ObservationIgnored private var frames: [String: [Int: [CGImage]]] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    var isLoading: Bool { !loading.isEmpty }

    enum Frame {
        case image(CGImage)
        case loading
        /// No Codex app, no sprite sheet: draw a plain stand-in.
        case missing
    }

    /// `null-signal` reads as "Null Signal".
    static func name(for pet: String) -> String {
        pet.split(separator: "-").map(\.capitalized).joined(separator: " ")
    }

    func loadIDs() async {
        guard ids.isEmpty else { return }
        ids = await Task.detached(priority: .utility) { PetCatalog().petIDs() }.value
    }

    func loadPreview(_ pet: String) async {
        guard previews[pet] == nil else { return }
        previews[pet] = await Self.cut(pet, [.resting], height: PetCatalog.frameHeight)[PetAnimation.resting.row]?.first
    }

    /// One frame of a pet, starting to load the pet the first time it is asked for.
    func frame(pet: String, row: Int, column: Int) -> Frame {
        if let rows = frames[pet] {
            guard let row = rows[row], column < row.count else { return .missing }
            return .image(row[column])
        }
        if loading.insert(pet).inserted {
            Task {
                // Only the pet in use is worth keeping.
                frames = [pet: await Self.cut(pet, PetAnimation.all, height: 80)]
                loading.remove(pet)
            }
        }
        return .loading
    }

    /// The frames of some animations, by row, at `height` pixels.
    private nonisolated static func cut(_ pet: String, _ animations: [PetAnimation], height: CGFloat) async -> [Int: [CGImage]] {
        guard let frames = PetCatalog().frames(for: pet) else { return [:] }
        let cell = CGSize(width: CGFloat(frames.width / PetAnimation.sheetColumns), height: PetCatalog.frameHeight)
        let size = CGSize(width: (cell.width / cell.height * height).rounded(), height: height)
        return Dictionary(uniqueKeysWithValues: animations.map { animation in
            let y = CGFloat(PetAnimation.all.firstIndex(of: animation) ?? 0) * cell.height
            return (animation.row, animation.durations.indices.compactMap { column in
                frames.cropping(to: CGRect(origin: CGPoint(x: CGFloat(column) * cell.width, y: y), size: cell)).flatMap { frame in
                    CGImage.draw(size, scale: 1) {
                        $0.interpolationQuality = .high
                        $0.draw(frame, in: CGRect(origin: .zero, size: size))
                    }
                }
            })
        })
    }
}

extension CGImage {
    /// Draws into a new bitmap of `size` points, origin at the bottom left.
    static func draw(_ size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        body(context)
        return context.makeImage()
    }
}
