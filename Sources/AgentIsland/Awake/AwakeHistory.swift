import Foundation
import Observation

/// One stretch of time in which the Mac was kept awake.
struct AwakeSpan: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var startedAt: Date
    /// While it goes on, when it was last seen to.
    var endedAt: Date
    /// Why it ended. Nil while it goes on.
    var ending: String?
    /// How long the Mac was up. One told to sleep, or closed, does so all the same.
    var seconds: Double = 0
    /// How much of that each thing kept it awake for. Two at once each count in full.
    var causes: [String: Double]

    /// The ones that mattered most come first.
    var names: [String] { causes.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key) }

    /// How much of it came after a date.
    func share(since date: Date?) -> Double {
        guard let date, startedAt < date else { return 1 }
        let length = endedAt.timeIntervalSince(startedAt)
        return length > 0 ? max(0, endedAt.timeIntervalSince(date) / length) : 0
    }
}

/// What kept the Mac awake, when, and why it ended. It stays on this Mac.
@MainActor
@Observable
final class AwakeHistory {
    /// The oldest is first.
    private(set) var spans: [AwakeSpan] = []

    /// Nil keeps nothing, which is what demos and tests want.
    @ObservationIgnored private var path: String?
    /// What keeps it awake now, by an id that stays the same when a chat gets another name.
    @ObservationIgnored private var causes: [String: String] = [:]
    /// The last name of everything that did in the stretch that goes on now, and how long each
    /// set of them did together.
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var parts: [Set<String>: Double] = [:]
    @ObservationIgnored private var lastUptime: TimeInterval = 0
    @ObservationIgnored private var savedAt = Date.distantPast

    static let most = 1000
    /// All that a crash can lose.
    static let saveEvery: TimeInterval = 300

    func open(_ path: String) {
        self.path = path
        spans = SavedList.read(from: FileManager.default.contents(atPath: path))
        guard let last = spans.indices.last, spans[last].ending == nil else { return }
        spans[last].ending = "Agent Island stopped without ending it"
        save()
    }

    /// These keep the Mac awake now, each by an id of its own. `uptime` stands still while it
    /// sleeps. Returns when to call again at the latest.
    @discardableResult
    func note(_ new: [String: String], now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Date? {
        guard path != nil else { return nil }
        let isGoing = spans.last.map { $0.ending == nil } ?? false
        if isGoing {
            add(now, uptime)
        } else {
            spans.append(AwakeSpan(startedAt: now, endedAt: now, causes: [:]))
            if spans.count > Self.most { spans.removeFirst(spans.count - Self.most) }
            (lastUptime, names, parts) = (uptime, [:], [:])
        }
        let isNew = !isGoing || new != causes
        causes = new
        if isNew {
            names.merge(new) { $1 }
            addUp()
        }
        if isNew || now.timeIntervalSince(savedAt) >= Self.saveEvery { save(now) }
        return savedAt + Self.saveEvery
    }

    func end(_ why: String, now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard path != nil, let last = spans.last, last.ending == nil else { return }
        add(now, uptime)
        spans[spans.count - 1].ending = why
        causes = [:]
        save(now)
    }

    /// Forgets everything, except that what goes on now starts anew.
    func clear(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let isGoing = spans.last.map { $0.ending == nil } ?? false, causes = causes
        spans = []
        if isGoing { note(causes, now: now, uptime: uptime) } else { save(now) }
    }

    private func add(_ now: Date, _ uptime: TimeInterval) {
        let index = spans.count - 1, passed = max(0, uptime - lastUptime)
        lastUptime = uptime
        spans[index].endedAt = max(spans[index].endedAt, now)
        spans[index].seconds += passed
        parts[Set(causes.keys), default: 0] += passed
        addUp()
    }

    /// Two by the same name count as one.
    private func addUp() {
        var added = Dictionary(names.values.map { ($0, 0.0) }) { first, _ in first }
        for (ids, seconds) in parts {
            for name in Set(ids.compactMap { names[$0] }) { added[name, default: 0] += seconds }
        }
        spans[spans.count - 1].causes = added
    }

    private func save(_ now: Date = Date()) {
        savedAt = now
        guard let path, let data = try? JSONEncoder().encode(spans) else { return }
        IslandPaths.ensureDirectory((path as NSString).deletingLastPathComponent)
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    #if DEBUG
    /// Stands in for the real ones in pictures.
    func show(_ sample: [AwakeSpan]) { spans = sample }
    #endif

    // MARK: - Adding it up

    struct Total: Equatable {
        struct Cause: Equatable, Identifiable {
            var id: String
            var seconds: Double
        }

        var seconds: Double = 0
        var times = 0
        /// The one that took longest is first.
        var causes: [Cause] = []
    }

    static func total(of spans: [AwakeSpan], since date: Date?) -> Total {
        var total = Total(), causes: [String: Double] = [:]
        for span in spans {
            let share = span.share(since: date)
            guard share > 0 else { continue }
            total.times += 1
            total.seconds += span.seconds * share
            for (cause, seconds) in span.causes { causes[cause, default: 0] += seconds * share }
        }
        total.causes = causes.map { .init(id: $0.key, seconds: $0.value) }.sorted { ($1.seconds, $0.id) < ($0.seconds, $1.id) }
        return total
    }

    /// One line for each, for a spreadsheet, with the newest first.
    static func text(of spans: [AwakeSpan]) -> String {
        func clean(_ text: String) -> String { text.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ") }
        let time = Date.ISO8601FormatStyle(timeZone: .current)
        return (["Start\tEnd\tSeconds awake\tFor\tWhy it ended"] + spans.reversed().map { span in
            [span.startedAt.formatted(time), span.ending == nil ? "" : span.endedAt.formatted(time), "\(Int(span.seconds.rounded()))",
             clean(span.names.joined(separator: ", ")), clean(span.ending ?? "Still going")].joined(separator: "\t")
        }).joined(separator: "\n")
    }
}

extension AwakeSession {
    /// A chat or a trigger is the same one under another name. What the timer waits for is not.
    var causeID: String {
        switch end {
        case .agent, .trigger: id
        default: "\(id) \(cause)"
        }
    }

    /// What to call it in the history.
    var cause: String {
        switch end {
        case .agent: title.isEmpty ? "A session" : title
        case .agents: "Waiting for an agent"
        case .trigger: title.isEmpty ? "A trigger" : title
        case .date: "A timer"
        case .never: "Turned on by hand"
        case .app(_, let name), .process(let name): name
        case .download(let path): (path as NSString).lastPathComponent
        }
    }
}
