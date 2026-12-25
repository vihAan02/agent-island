import AppKit
import Foundation
import Testing

@testable import AgentIsland

private extension AwakeHistory {
    /// For things that keep their names.
    @discardableResult
    func note(_ names: [String], now: Date = Date(), uptime: TimeInterval = 0) -> Date? {
        note(Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }), now: now, uptime: uptime)
    }
}

@MainActor
@Suite("The history, and the menu bar icon")
struct AwakeHistoryTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private var path: String { folder.appending(path: "history.json").path }
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func opened() -> AwakeHistory {
        let history = AwakeHistory()
        history.open(path)
        return history
    }

    @Test("Adds up what each thing kept it awake for, and leaves out time spent asleep")
    func spans() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = opened(), start = Self.start
        history.note(["Repo audit"], now: start, uptime: 1000)
        history.note(["Repo audit", "Desk"], now: start + 100, uptime: 1100)
        // Asleep for 500 of these 600 seconds.
        history.note(["Desk"], now: start + 700, uptime: 1200)
        history.end("Desk no longer holds", now: start + 760, uptime: 1260)
        history.end("Twice", now: start + 800, uptime: 1300)
        let span = history.spans[0]
        #expect(history.spans.count == 1 && span.ending == "Desk no longer holds")
        #expect(span.seconds == 260 && span.causes == ["Repo audit": 200, "Desk": 160] && span.names == ["Repo audit", "Desk"])
        #expect(span.startedAt == start && span.endedAt == start + 760)
        #expect(opened().spans == history.spans)
    }

    @Test("A chat that gets another name takes its time along, and leaves that of others by the old name")
    func renamed() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = opened(), start = Self.start
        history.note(["a": "A session", "b": "A session"], now: start, uptime: 0)
        #expect(history.spans[0].causes == ["A session": 0])
        // For the next 40 of these seconds, only one of the two.
        history.note(["a": "A session"], now: start + 100, uptime: 100)
        history.note(["a": "A session", "b": "A session"], now: start + 140, uptime: 140)
        #expect(history.spans[0].causes == ["A session": 140], "two by one name count once")
        history.note(["a": "Repo audit", "b": "A session"], now: start + 150, uptime: 150)
        #expect(history.spans[0].causes == ["Repo audit": 150, "A session": 110])
        history.end("Repo audit finished", now: start + 160, uptime: 160)
        #expect(history.spans[0].causes == ["Repo audit": 160, "A session": 120])
        // The next stretch knows nothing of it.
        history.note(["b": "A session"], now: start + 200, uptime: 200)
        history.end("A session finished", now: start + 210, uptime: 210)
        #expect(history.spans[1].causes == ["A session": 10])
        func timer(_ end: AwakeSession.End) -> String { AwakeSession(end: end, title: "", startedAt: start).causeID }
        #expect(timer(.never) != timer(.process(name: "ffmpeg")) && timer(.date(start)) == timer(.date(start + 60)))
    }

    @Test("After a crash, it says so, and has lost five minutes at most")
    func crash() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = opened(), start = Self.start
        #expect(history.note(["A timer"], now: start, uptime: 0) == start + 300)
        #expect(history.note(["A timer"], now: start + 200, uptime: 200) == start + 300)
        #expect(history.note(["A timer"], now: start + 300, uptime: 300) == start + 600)
        history.note(["A timer"], now: start + 590, uptime: 590)
        let after = opened()
        #expect(after.spans.first?.seconds == 300 && after.spans.first?.endedAt == start + 300)
        #expect(after.spans.first?.ending == "Agent Island stopped without ending it")
        after.note(["A timer"], now: start + 700, uptime: 10)
        #expect(after.spans.count == 2 && after.spans[1].seconds == 0 && after.spans[1].ending == nil)
    }

    @Test("Keeps the last thousand, and clearing leaves only what goes on now")
    func limits() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Self.start
        let old = (0..<AwakeHistory.most).map { AwakeSpan(startedAt: start + Double($0), endedAt: start + Double($0), ending: "\($0)", causes: [:]) }
        try? JSONEncoder().encode(old).write(to: URL(fileURLWithPath: path))
        let history = opened()
        history.note(["Desk"], now: start + 5000, uptime: 0)
        #expect(history.spans.count == AwakeHistory.most && history.spans.first?.ending == "1")
        history.clear(now: start + 5060, uptime: 60)
        history.end("The time is up", now: start + 5070, uptime: 70)
        #expect(history.spans.map(\.causes) == [["Desk": 10]])
        history.clear()
        #expect(history.spans.isEmpty && opened().spans.isEmpty)
        // A demo or a test never opens one, so it keeps none.
        let closed = AwakeHistory()
        #expect(closed.note(["Desk"]) == nil && closed.spans.isEmpty)
    }

    @Test("A file that cannot be read starts it anew")
    func broken() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("not json".utf8).write(to: URL(fileURLWithPath: path))
        #expect(opened().spans.isEmpty)
    }

    @Test("One entry that cannot be read does not take the others with it")
    func oneBroken() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = AwakeSpan(startedAt: Self.start, endedAt: Self.start + 60, ending: "The time is up", seconds: 60, causes: ["A timer": 60])
        var entries = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([good, good])) as? [[String: Any]])
        entries[0]["causes"] = "from a later version"
        try JSONSerialization.data(withJSONObject: entries).write(to: URL(fileURLWithPath: path))
        #expect(opened().spans == [good])
    }

    @Test("Totals count only the part that came after a date, with the longest first")
    func totals() {
        let start = Self.start
        let spans = [
            AwakeSpan(startedAt: start - 7200, endedAt: start - 3600, ending: "a", seconds: 3600, causes: ["Old": 3600]),
            AwakeSpan(startedAt: start - 100, endedAt: start + 300, ending: "b", seconds: 200, causes: ["Repo audit": 200, "Desk": 40]),
            AwakeSpan(startedAt: start + 400, endedAt: start + 500, seconds: 100, causes: ["Desk": 100]),
        ]
        let recent = AwakeHistory.total(of: spans, since: start)
        #expect(recent.seconds == 250 && recent.times == 2)
        #expect(recent.causes == [.init(id: "Repo audit", seconds: 150), .init(id: "Desk", seconds: 130)])
        let all = AwakeHistory.total(of: spans, since: nil)
        #expect(all.seconds == 3900 && all.times == 3 && all.causes.first?.id == "Old")
        #expect(AwakeHistory.total(of: [], since: nil) == .init())
        #expect(HistoryPane.Period.week.start(from: start) == Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: start)))
    }

    @Test("Copies as a table, whatever is in the names")
    func table() {
        let span = AwakeSpan(startedAt: Self.start, endedAt: Self.start + 60, ending: "Tab\there finished", seconds: 59.6, causes: ["Tab\there": 60, "Line\nbreak": 5])
        let going = AwakeSpan(startedAt: Self.start + 90, endedAt: Self.start + 95, seconds: 5, causes: ["Desk": 5])
        let lines = AwakeHistory.text(of: [span, going]).split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        #expect(lines.count == 3 && lines.allSatisfy { $0.count == 5 })
        #expect(lines[1][1].isEmpty && lines[1][4] == "Still going")
        #expect(lines[2][2...] == ["60", "Tab here, Line break", "Tab here finished"])
        #expect((try? Date(lines[2][0], strategy: .iso8601)) == Self.start)
    }

    @Test("Every icon exists, and looks different while the Mac is kept awake")
    func icons() {
        for icon in MenuIcon.allCases where icon != .own {
            let names = [true, false].compactMap { icon.symbol(isAwake: $0) }
            #expect(Set(names).count == 2, "\(icon)")
            for name in names { #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)") }
        }
        #expect(MenuIcon.own.symbol(isAwake: true) == nil)
    }

    @Test("An image of the user's own is made to fit, and is fainter while the Mac may sleep")
    func ownImage() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.tiff"), kept = folder.appending(path: "icon.png").path
        let red = NSImage(size: NSSize(width: 400, height: 200), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        try #require(red.tiffRepresentation).write(to: original)
        #expect(MenuIcon.keep(original, at: kept))
        try FileManager.default.removeItem(at: original)
        func alpha(_ isAwake: Bool) throws -> Double {
            let image = try #require(MenuIcon.own(isAwake: isAwake, isPlain: false, at: kept))
            #expect(image.size == NSSize(width: 36, height: 18) && !image.isTemplate)
            let pixels = try #require(image.tiffRepresentation), bitmap = try #require(NSBitmapImageRep(data: pixels))
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)).alphaComponent
        }
        #expect(try alpha(true) > 0.99 && abs(alpha(false) - 0.45) < 0.02)
        #expect(MenuIcon.own(isAwake: true, isPlain: true, at: kept)?.isTemplate == true)
        // Not an image, or none at all.
        try Data("text".utf8).write(to: original)
        #expect(!MenuIcon.keep(original, at: kept) && MenuIcon.own(isAwake: true, isPlain: true, at: folder.path + "/none.png") == nil)
        #expect(MenuIcon.own(isAwake: true, isPlain: true, at: kept) != nil)
    }
}
