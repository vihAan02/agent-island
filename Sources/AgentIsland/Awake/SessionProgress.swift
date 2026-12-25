import Foundation

/// How far along a session is: all that keeping the Mac awake for it needs to know.
struct SessionProgress: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case working
        /// Stopped on a question, a plan, or a permission.
        case needsUser
        /// The turn has ended, however it ended.
        case over
    }

    var stage: Stage
    /// When it got to this stage.
    var since: Date
    /// When a tool last ran in it, a subagent's included.
    var lastWork: Date
    /// When it last said anything, for one that no list vouches for: a Codex chat, or Claude
    /// run by a script. If its program dies, nothing says so. Nil while Claude lists it.
    var lastHeard: Date?
    var leftovers = Leftovers()
    /// The usage limit it ran into, if that is why it is over.
    var limit: UsageLimit?
    /// Whether any of this was seen to happen. When the app has only just started, a chat that
    /// sits idle is no more than a name on a list.
    var isNews = true
}

/// What a turn left running when it ended, as its Stop hook tells it. All of it is
/// guesswork from then on, since nothing says when one of these ends unless Claude goes
/// back to work.
struct Leftovers: Equatable, Sendable {
    /// Subagents, workflows, monitors, and the like. Claude picks up again when they end.
    var tasks = 0
    /// Shell commands: a test run that will finish, or a dev server that never does.
    var shells = 0
    var wakeups: [Wakeup] = []
    /// When the turn ended.
    var at = Date.distantPast
}

/// A time Claude has set to wake a session itself: `/loop`, or a scheduled prompt.
struct Wakeup: Equatable, Sendable {
    private let minutes, hours, days, months, weekdays: Set<Int>
    /// Cron runs on either, when both the day and the weekday are given.
    private let eitherDay: Bool
    let repeats: Bool

    /// Reads a five-part cron schedule, in local time. Nil for anything else.
    init?(schedule: String, repeats: Bool) {
        let parts = schedule.split(separator: " ").map(String.init)
        guard parts.count == 5,
              let minutes = Self.values(parts[0], in: 0...59), let hours = Self.values(parts[1], in: 0...23),
              let days = Self.values(parts[2], in: 1...31), let months = Self.values(parts[3], in: 1...12),
              let weekdays = Self.values(parts[4], in: 0...7) else { return nil }
        (self.minutes, self.hours, self.days, self.months) = (minutes, hours, days, months)
        // Sunday is 0 or 7.
        self.weekdays = Set(weekdays.map { $0 % 7 })
        eitherDay = !parts[2].hasPrefix("*") && !parts[4].hasPrefix("*")
        self.repeats = repeats
    }

    /// `*`, `5`, `1-5`, `*/10`, `0-30/5`, and lists of those.
    private static func values(_ field: String, in range: ClosedRange<Int>) -> Set<Int>? {
        var values: Set<Int> = []
        for item in field.split(separator: ",", omittingEmptySubsequences: false) {
            let halves = item.split(separator: "/", omittingEmptySubsequences: false)
            guard let span = halves.first, halves.count <= 2 else { return nil }
            var step = 1
            if halves.count == 2 {
                guard let given = Int(halves[1]), given > 0 else { return nil }
                step = given
            }
            let ends = span.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            let bounds: ClosedRange<Int>
            switch (ends.count, ends.first ?? nil, ends.last ?? nil) {
            case _ where span == "*": bounds = range
            case (1, let only?, _): bounds = halves.count == 2 ? only...max(only, range.upperBound) : only...only
            case (2, let low?, let high?) where low <= high: bounds = low...high
            default: return nil
            }
            guard range.contains(bounds.lowerBound), range.contains(bounds.upperBound) else { return nil }
            values.formUnion(stride(from: bounds.lowerBound, through: bounds.upperBound, by: step))
        }
        return values
    }

    /// The next minute it goes off after `date`, looking only `window` ahead.
    func next(after date: Date, within window: TimeInterval, calendar: Calendar = .current) -> Date? {
        var minute = Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60)
        while minute.timeIntervalSince(date) <= window {
            let now = calendar.dateComponents([.minute, .hour, .day, .month, .weekday], from: minute)
            let isDay = days.contains(now.day!), isWeekday = weekdays.contains(now.weekday! - 1)
            if minutes.contains(now.minute!), hours.contains(now.hour!), months.contains(now.month!),
               eitherDay ? isDay || isWeekday : isDay && isWeekday { return minute }
            minute += 60
        }
        return nil
    }
}
