import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import AgentIsland

@Suite("Clawd")
struct ClawdTests {
    @Test("Block characters expand to the right sub-pixels")
    func decodesQuadrants() {
        // ▛ is every quadrant but the lower right; █ is all four.
        let frame = ClawdFrame(rows: ["▛█"])
        #expect(frame.isSet(x: 0, y: 0) && frame.isSet(x: 1, y: 0) && frame.isSet(x: 0, y: 1))
        #expect(!frame.isSet(x: 1, y: 1), "the gap is Clawd's eye")
        #expect(frame.isSet(x: 2, y: 0) && frame.isSet(x: 3, y: 1))
    }

    @Test("Every pose has two eyes, four feet, and a body in one piece", arguments: ClawdPose.allCases)
    func posesDecode(pose: ClawdPose) {
        let frame = ClawdFrame(pose)
        func run(_ y: Int) -> [Bool] { (0..<ClawdFrame.width).map { frame.isSet(x: $0, y: y) } }

        // The eyes are unlit sub-pixels inside the head band.
        #expect((3..<15).filter { !run(0)[$0] || !run(1)[$0] }.count == 2)
        #expect(run(4).filter(\.self).count == 4 && !run(5).contains(true))
        // Every foot hangs off the torso, so none of them floats.
        #expect(zip(run(3), run(4)).allSatisfy { torso, foot in torso || !foot })
    }

    @Test("Poses are different frames")
    func posesDiffer() {
        #expect(Set(ClawdPose.allCases.map { ClawdFrame($0).pixels }).count == ClawdPose.allCases.count)
    }

    @Test("Each status gets its own pose loop")
    func animationsPerStatus() {
        let working = ClawdAnimation.animation(for: .working, secondsInStatus: 0)
        #expect(working.poses.contains(.lookLeft) && working.poses.contains(.lookRight))
        #expect(working.pose(at: 0) == .lookLeft)
        #expect(working.pose(at: 0.4) == .standing)

        #expect(ClawdAnimation.animation(for: .question, secondsInStatus: 0).poses.first == .armsUp)
        #expect(ClawdAnimation.animation(for: .complete, secondsInStatus: 0.2).poses == [.armsUp])
        #expect(ClawdAnimation.animation(for: .complete, secondsInStatus: 5).poses == [.standing])
        if case .shake = ClawdAnimation.animation(for: .error, secondsInStatus: 0).motion {} else {
            Issue.record("errors should shake")
        }
    }
}

@Suite("Codex pets")
struct PetTests {
    @Test("Frame timings walk the row and loop")
    func frameSelection() {
        let working = PetAnimation.working
        #expect(working.frame(at: 0) == 0)
        #expect(working.frame(at: 0.13) == 1)
        #expect(working.frame(at: working.totalDuration - 0.01) == 5)
        #expect(working.frame(at: working.totalDuration + 0.01) == 0, "the loop wraps")
    }

    @Test("Statuses map onto the contract's rows")
    func statusRows() {
        #expect(PetAnimation.animation(for: .working, secondsInStatus: 0).row == 7)
        #expect(PetAnimation.animation(for: .question, secondsInStatus: 0).row == 6)
        #expect(PetAnimation.animation(for: .plan, secondsInStatus: 0).row == 8)
        #expect(PetAnimation.animation(for: .error, secondsInStatus: 0).row == 5)
        #expect(PetAnimation.animation(for: .complete, secondsInStatus: 0.2).row == 4)
        #expect(PetAnimation.animation(for: .complete, secondsInStatus: 9).row == 0)
        #expect(PetAnimation.animation(for: .idle, secondsInStatus: 0).row == 0)
    }

    @Test("Frames come out of the installed Codex app, and out of the cache after that", .enabled(if: codexAppInstalled))
    func readsInstalledPet() throws {
        let directory = NSTemporaryDirectory() + "agent-island-cache-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let catalog = PetCatalog(cacheDirectory: directory)
        #expect(catalog.builtInPetIDs().contains("codex"))

        let frames = try #require(catalog.frames(for: "codex"))
        #expect(frames.height == PetAnimation.all.count * Int(PetCatalog.frameHeight))
        let cached = try FileManager.default.contentsOfDirectory(atPath: directory)
        #expect(cached.count == 1)
        #expect(catalog.frames(for: "codex")?.width == frames.width)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == cached)
    }

    @Test("The archive's index leads to each file", .enabled(if: codexAppInstalled))
    func readsAsarIndex() throws {
        let sheets = IslandPaths.codexArchives.compactMap(AsarReader.init).flatMap { reader in
            reader.files(inDirectory: "webview/assets").filter { $0.key.hasPrefix("codex-spritesheet-v") }.map { reader.data(for: $0.value)?.count == $0.value.size }
        }
        #expect(!sheets.isEmpty && sheets.allSatisfy(\.self))
    }

    @Test("Picking another pet leaves the old one in the circle until the new one is ready")
    @MainActor func oldPetStaysWhileLoading() async throws {
        let drawing = CircleDrawing(), session = AgentSession(id: "codex:a", kind: .codex)
        func draw(_ pet: String) -> CGImage? {
            drawing.update(session, pet: pet, diameter: 28, scale: 2, clock: 0, now: Date())
            // Contents only ever holds the pictures `CircleDrawing` puts there.
            return drawing.mascot.contents.map { $0 as! CGImage }
        }
        // Neither pet exists, so each loads and then turns into the stand-in.
        #expect(draw("no-such-pet") == nil)
        while PetStore.shared.isLoading { try await Task.sleep(for: .milliseconds(5)) }
        let standIn = try #require(draw("no-such-pet"))
        #expect(draw("nor-this-one") === standIn)
        while PetStore.shared.isLoading { try await Task.sleep(for: .milliseconds(5)) }
    }
}

@Suite("Pet catalog fallbacks")
struct PetCatalogFallbackTests {
    @Test("A missing app yields no pets rather than a crash")
    func handlesMissingApp() {
        let catalog = PetCatalog(
            archives: ["/nope/app.asar"],
            petsDirectory: "/nope/pets",
            cacheDirectory: NSTemporaryDirectory()
        )
        #expect(catalog.builtInPetIDs().isEmpty)
        #expect(catalog.customPets().isEmpty)
        #expect(catalog.frames(for: "codex") == nil)
    }

    @Test("A hatched pet in ~/.codex/pets is found")
    func findsCustomPet() throws {
        let root = NSTemporaryDirectory() + "island-pets-\(UUID().uuidString)"
        let petDirectory = root + "/sparky"
        try FileManager.default.createDirectory(atPath: petDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let manifest = """
            {"id":"sparky","displayName":"Sparky","spriteVersionNumber":2,
             "spritesheetPath":"spritesheet.webp"}
            """
        try Data(manifest.utf8).write(to: URL(fileURLWithPath: petDirectory + "/pet.json"))
        try Data("RIFF".utf8).write(to: URL(fileURLWithPath: petDirectory + "/spritesheet.webp"))

        let catalog = PetCatalog(archives: ["/nope"], petsDirectory: root, cacheDirectory: root)
        #expect(catalog.customPets() == ["sparky": petDirectory + "/spritesheet.webp"])
    }

    @Test("A picture too small to hold the frames is no sheet, and no crash", arguments: [CGSize(width: 200, height: 5), CGSize(width: 3, height: 200)])
    func tinySheet(size: CGSize) throws {
        let root = NSTemporaryDirectory() + "island-pets-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/dot", withIntermediateDirectories: true)
        try Data(#"{"id":"dot","spritesheetPath":"dot.png"}"#.utf8).write(to: URL(fileURLWithPath: root + "/dot/pet.json"))
        let picture = try #require(CGImage.draw(size, scale: 1) { $0.fill(CGRect(origin: .zero, size: size)) })
        let file = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: root + "/dot/dot.png") as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, picture, nil)
        #expect(CGImageDestinationFinalize(file))
        #expect(PetCatalog(archives: ["/nope"], petsDirectory: root, cacheDirectory: root + "/cache").frames(for: "dot") == nil)
    }
}

/// The pet tests read real art out of ChatGPT.app, so they only run where it is installed.
private let codexAppInstalled = !PetCatalog().builtInPetIDs().isEmpty
