import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One animation of the pet sprite sheet: which row, and how long each of its
/// frames holds. Rows and timings come from the pet contract shipped with the Codex
/// app (`hatch-pet/references/animation-rows.md`).
struct PetAnimation: Sendable, Equatable {
    /// The v2 sheet is a grid of this many cells.
    static let sheetColumns = 8, sheetRows = 11

    var row: Int
    var durations: [Double]

    var totalDuration: Double { durations.reduce(0, +) }

    /// The column to draw at `time` seconds into the loop.
    func frame(at time: Double) -> Int {
        var remaining = time.truncatingRemainder(dividingBy: totalDuration)
        for (index, duration) in durations.enumerated() {
            if remaining < duration { return index }
            remaining -= duration
        }
        return durations.count - 1
    }

    /// Finished and idle pets sit still, on the idle row's first frame.
    static let resting = PetAnimation(row: 0, durations: [1])
    static let jumping = PetAnimation(row: 4, durations: [0.14, 0.14, 0.14, 0.14, 0.28])
    static let failed = PetAnimation(row: 5, durations: Array(repeating: 0.14, count: 7) + [0.24])
    static let waiting = PetAnimation(row: 6, durations: Array(repeating: 0.15, count: 5) + [0.26])
    static let working = PetAnimation(row: 7, durations: Array(repeating: 0.12, count: 5) + [0.22])
    static let review = PetAnimation(row: 8, durations: Array(repeating: 0.15, count: 5) + [0.28])
    static let all = [resting, jumping, failed, waiting, working, review]

    static func animation(for status: AgentStatus, secondsInStatus: Double) -> PetAnimation {
        switch status {
        case .working: working
        case .question: waiting
        case .plan: review
        case .error: failed
        // Two whole jumps, then the pet settles down.
        case .complete: secondsInStatus < 2 * jumping.totalDuration ? jumping : resting
        case .idle, .waiting: resting
        }
    }
}

/// Finds pet sprite sheets: the built-in ones inside the Codex app, and any custom
/// pet the user hatched into `~/.codex/pets`.
///
/// The art is never copied into this repo. It is read out of the installed app at
/// runtime, and only the frames in use are kept, under `~/Library/Caches/AgentIsland`.
struct PetCatalog: Sendable {
    var archives = IslandPaths.codexArchives
    var petsDirectory = IslandPaths.codexPets
    var cacheDirectory = IslandPaths.cacheDirectory

    /// Custom pets first, then the pets bundled with the Codex app.
    func petIDs() -> [String] {
        let custom = customPets().keys.sorted()
        return custom + builtInPetIDs().filter { !custom.contains($0) }
    }

    func builtInPetIDs() -> [String] {
        Set(archives.flatMap { AsarReader(path: $0).map { sheets(in: $0).keys } ?? [:].keys }).sorted()
    }

    /// The full sheet of every pet in an archive. Names look like
    /// `codex-spritesheet-v6.922b99db4b.webp`, and each pet also has a small one-row
    /// sheet named the same way, so the biggest file is the one to use.
    private func sheets(in reader: AsarReader) -> [String: AsarReader.Entry] {
        var sheets: [String: AsarReader.Entry] = [:]
        for (name, entry) in reader.files(inDirectory: "webview/assets") where name.hasSuffix(".webp") {
            guard let range = name.range(of: "-spritesheet-v") else { continue }
            let pet = String(name[..<range.lowerBound])
            if entry.size > sheets[pet]?.size ?? 0 { sheets[pet] = entry }
        }
        return sheets
    }

    /// The user's own pets: the sheet each one's `pet.json` names.
    func customPets() -> [String: String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: petsDirectory)) ?? []
        var pets: [String: String] = [:]
        for name in names {
            let directory = petsDirectory + "/" + name
            guard let data = FileManager.default.contents(atPath: directory + "/pet.json"),
                  let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let sheet = directory + "/" + ((manifest["spritesheetPath"] as? String) ?? "spritesheet.webp")
            if FileManager.default.fileExists(atPath: sheet) { pets[(manifest["id"] as? String) ?? name] = sheet }
        }
        return pets
    }

    /// The height of a frame in `frames(for:)`, in pixels.
    static let frameHeight: CGFloat = 144

    /// The frames `petID` is drawn with: a row for each of `PetAnimation.all`.
    ///
    /// Decoding a whole sheet takes a second of processor time, so this is made once,
    /// and again when the art changes: its date is in the name of the cached copy.
    func frames(for petID: String) -> CGImage? {
        for source in [customPets()[petID]].compactMap(\.self) + archives {
            guard let date = IslandPaths.modified(source) else { continue }
            let name = "\(petID)@\(Int(date.timeIntervalSince1970)).png", cached = URL(fileURLWithPath: cacheDirectory + "/" + name)
            if let frames = (try? Data(contentsOf: cached)).flatMap(Self.decode) { return frames }

            let data = source.hasSuffix(".asar")
                ? AsarReader(path: source).flatMap { reader in sheets(in: reader)[petID].flatMap(reader.data) }
                : FileManager.default.contents(atPath: source)
            guard let sheet = data.flatMap(Self.decode), let frames = Self.shrink(sheet) else { continue }

            IslandPaths.ensureDirectory(cacheDirectory)
            // Frames from older art, and the whole sheets that used to be kept, go.
            for old in (try? FileManager.default.contentsOfDirectory(atPath: cacheDirectory)) ?? []
            where old.hasPrefix(petID + "@") || old.hasSuffix(".webp") {
                try? FileManager.default.removeItem(atPath: cacheDirectory + "/" + old)
            }
            if let file = CGImageDestinationCreateWithURL(cached as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(file, frames, nil)
                CGImageDestinationFinalize(file)
            }
            return frames
        }
        return nil
    }

    private static func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap {
            CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
    }

    /// The rows in use, cell by cell so that no frame bleeds into the next.
    private static func shrink(_ sheet: CGImage) -> CGImage? {
        let cell = CGSize(width: sheet.width / PetAnimation.sheetColumns, height: sheet.height / PetAnimation.sheetRows)
        // Anyone can make a pet, and not every picture is a sheet of frames.
        guard cell.width >= 1, cell.height >= 1 else { return nil }
        let height = frameHeight, width = (cell.width / cell.height * height).rounded()
        let rows = PetAnimation.all.count
        return CGImage.draw(CGSize(width: width * CGFloat(PetAnimation.sheetColumns), height: height * CGFloat(rows)), scale: 1) { context in
            context.interpolationQuality = .high
            for (index, animation) in PetAnimation.all.enumerated() {
                for column in animation.durations.indices {
                    let origin = CGPoint(x: CGFloat(column) * cell.width, y: CGFloat(animation.row) * cell.height)
                    guard let frame = sheet.cropping(to: CGRect(origin: origin, size: cell)) else { continue }
                    context.draw(frame, in: CGRect(x: CGFloat(column) * width, y: CGFloat(rows - 1 - index) * height, width: width, height: height))
                }
            }
        }
    }

    /// The pet the user picked in the Codex app, when that can be read.
    static func preferredPetID(codexDirectory: String = IslandPaths.codexDirectory) -> String {
        guard
            let data = FileManager.default.contents(atPath: codexDirectory + "/.codex-global-state.json"),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let persisted = root["electron-persisted-atom-state"] as? [String: Any]
        else { return "codex" }

        for key in ["selected-pet-avatar-id", "pet-avatar-id", "first-awake-pet-notification-avatar-ids"] {
            let value = persisted[key] as? String ?? (persisted[key] as? [String])?.first
            if let value, !value.isEmpty { return value }
        }
        return "codex"
    }
}
