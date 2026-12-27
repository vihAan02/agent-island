import Foundation

/// The three meters under the notch.
enum Meter: Int, CaseIterable, Sendable {
    case fiveHours, week, context

    var name: String {
        switch self {
        case .fiveHours: "5 hours"
        case .week: "1 week"
        case .context: "Context"
        }
    }

    /// What it goes by inside its ring.
    var letter: String {
        switch self {
        case .fiveHours: "5"
        case .week: "W"
        case .context: "C"
        }
    }
}

/// How the meters look.
enum MeterStyle: String, CaseIterable, Identifiable, Sendable {
    /// Small, each unrolling into a bar when clicked. The default.
    case rings
    /// Taller, with every name and figure in view.
    case bars

    var id: Self { self }
    var label: String { self == .rings ? "Rings" : "Bars" }
}

/// How much of a conversation's context is taken.
struct ContextUse: Sendable, Equatable {
    /// What Claude Code compacts a big model at, unless told otherwise.
    private static let usualWindow = 400_000

    var tokens: Int
    var model: String?
    /// All that the model can hold, when that is known.
    var size: Int?
    /// The window set for this model, when the user has set one.
    var window: Int?

    /// What the agent counts against. For Claude that is the window it compacts in, as in
    /// its own `/context`, and not all that the model could hold.
    var limit: Int {
        let size = size ?? (tokens > 200_000 ? 1_000_000 : 200_000)
        let limit = min(size, window ?? Self.usualWindow)
        return tokens > limit ? max(size, tokens) : limit
    }

    var share: Double { min(1, Double(tokens) / Double(max(1, limit))) }

    /// `claude-opus-5-6` reads as Opus 5.6.
    var modelName: String? {
        guard let model, model.hasPrefix("claude-") else { return model }
        // A dated name ends in its date.
        let parts = model.dropFirst(7).split(separator: "-").filter { $0.count < 8 || Int($0) == nil }
        let words = parts.filter { Int($0) == nil }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return (words + [parts.filter { Int($0) != nil }.joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// How much of a plan's limits is used, as the agent itself last heard it.
struct UsageLimits: Sendable, Equatable {
    struct Window: Sendable, Equatable {
        /// From 0 to 1.
        var used: Double
        var resetsAt: Date?
        var length: TimeInterval

        /// Nil once it has reset: what was used since then is anyone's guess.
        func used(at now: Date) -> Double? { resetsAt.map { $0 > now } ?? true ? used : nil }

        /// When it runs out if it goes on being used at this rate, or nil when it lasts to
        /// the reset. A window that has only just begun says nothing yet.
        func runsOut(at now: Date) -> Date? {
            guard let resetsAt, used > 0.02, used < 1 else { return nil }
            let start = resetsAt.addingTimeInterval(-length), elapsed = now.timeIntervalSince(start)
            guard elapsed > length / 20 else { return nil }
            let end = start.addingTimeInterval(elapsed / used)
            return end < resetsAt ? end : nil
        }
    }

    static let fiveHours: TimeInterval = 5 * 3600
    static let week: TimeInterval = 7 * 86_400

    var fiveHours: Window?
    var week: Window?
    var readAt: Date

    func window(_ meter: Meter) -> Window? {
        switch meter {
        case .fiveHours: fiveHours
        case .week: week
        case .context: nil
        }
    }
}

/// What a meter shows: how full it is, and what it says once unfolded.
struct MeterReading: Equatable {
    struct Line: Equatable {
        var text: String
        var trailing: String?
        /// It says that something is about to run out.
        var isWarning = false
    }

    /// From 0 to 1, or nil when that is not known.
    var share: Double?
    var lines: [Line]

    /// The most any of them says.
    static let mostLines = 3

    static func all(session: AgentSession, limits: UsageLimits?, now: Date) -> [MeterReading] {
        Meter.allCases.map { MeterReading($0, session: session, limits: limits, now: now) }
    }

    var percent: String { share.map { "\(Int(($0 * 100).rounded()))%" } ?? "\u{2013}" }

    init(_ meter: Meter, session: AgentSession, limits: UsageLimits?, now: Date) {
        if meter == .context {
            self.init(context: session.context, kind: session.kind)
        } else {
            self.init(window: limits?.window(meter), readAt: limits?.readAt, kind: session.kind, now: now)
        }
    }

    private init(context: ContextUse?, kind: AgentKind) {
        guard let context else {
            lines = [Line(text: "Shows after its next answer")]
            return
        }
        share = context.share
        let left = max(0, context.limit - context.tokens)
        lines = [Line(text: "\(Self.count(context.tokens)) of \(Self.count(context.limit)) tokens", trailing: "\(Self.count(left)) left")]
        // Claude Code keeps this much free to compact in.
        if kind == .claude { lines.append(Line(text: "Compacts near \(Self.count(context.limit - 33_000))", isWarning: left < 60_000)) }
        if let model = context.modelName { lines.append(Line(text: model)) }
    }

    private init(window: UsageLimits.Window?, readAt: Date?, kind: AgentKind, now: Date) {
        guard let window, let readAt else {
            lines = [Line(text: "\(kind.name) has not said yet")]
            return
        }
        let checked = Line(text: "Checked \(now.timeIntervalSince(readAt) < 60 ? "just now" : "\(Self.time(now.timeIntervalSince(readAt))) ago")")
        guard let used = window.used(at: now) else {
            lines = [Line(text: "Has reset since"), checked]
            return
        }
        share = used
        lines = []
        if let resetsAt = window.resetsAt {
            let left = resetsAt.timeIntervalSince(now)
            // The day matters only when it could be another one.
            let time = left < 86_400 ? resetsAt.formatted(.dateTime.hour().minute())
                : "\(resetsAt.formatted(.dateTime.weekday())) \(resetsAt.formatted(.dateTime.hour().minute()))"
            lines.append(Line(text: "Resets \(time)", trailing: Self.time(left)))
        }
        if used >= 1 {
            lines.append(Line(text: "Used up", isWarning: true))
        } else if let end = window.runsOut(at: now) {
            lines.append(Line(text: "At this pace, gone in \(Self.time(end.timeIntervalSince(now)))", isWarning: true))
        } else {
            lines.append(Line(text: "At this pace, it lasts"))
        }
        lines.append(checked)
    }

    /// 187,400 reads as 187k, and 1,000,000 as 1M.
    static func count(_ tokens: Int) -> String {
        if tokens < 1000 { return "\(tokens)" }
        if tokens < 999_500 { return "\((tokens + 500) / 1000)k" }
        let tenths = (tokens + 50_000) / 100_000
        return tenths % 10 == 0 ? "\(tenths / 10)M" : "\(tenths / 10).\(tenths % 10)M"
    }

    /// The two largest units: `4h 58m`, or `1d 15h`.
    static func time(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60), hours = minutes / 60
        return hours >= 24 ? "\(hours / 24)d \(hours % 24)h" : hours > 0 ? "\(hours)h \(minutes % 60)m" : "\(max(1, minutes))m"
    }
}
