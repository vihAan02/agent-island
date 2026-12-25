import Foundation

/// What an `agentisland://` link asks for, and AppleScript and Shortcuts with it. Any app or
/// web page can open a link, so one can do nothing beyond keeping the Mac awake or letting
/// it sleep.
enum AwakeLink: Equatable, Sendable {
    /// `agentisland://signal?name=build&state=on`
    case signal(name: String, isOn: Bool)
    /// `agentisland://start?minutes=60`. With no minutes, until it is ended.
    case start(minutes: Int?)
    /// `agentisland://start?session=<id>`: until that session finishes.
    case startUntilFinished(session: String)
    /// `agentisland://extend?minutes=30`: gives a timer longer.
    case extend(minutes: Int)
    /// `agentisland://end`: whatever is keeping the Mac awake.
    case end
    /// `agentisland://triggers?state=off` pauses them.
    case triggers(isOn: Bool)

    /// Up to a week.
    static let minutes = 1...10080

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "agentisland", let link = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // Nil only if it is not there at all: one with nothing after it is a mistake.
        func value(_ name: String) -> String? { link.queryItems?.first { $0.name.lowercased() == name }.map { $0.value ?? "" } }
        let state = ["on": true, "off": false][value("state")?.lowercased() ?? "on"]
        let minutes = value("minutes").map { text in Int(text).flatMap { Self.minutes.contains($0) ? $0 : nil } }
        switch link.host?.lowercased() {
        case "signal":
            guard let name = value("name")?.trimmingCharacters(in: .whitespaces), (1...100).contains(name.count), let state else { return nil }
            self = .signal(name: name, isOn: state)
        case "start":
            // Minutes that make no sense must not come to mean for ever, nor may a session that
            // a script had no id for.
            if let session = value("session") {
                guard !session.isEmpty else { return nil }
                self = .startUntilFinished(session: session)
            } else if case .some(nil) = minutes {
                return nil
            } else {
                self = .start(minutes: minutes ?? nil)
            }
        case "extend":
            guard let minutes = minutes ?? nil else { return nil }
            self = .extend(minutes: minutes)
        case "end":
            self = .end
        case "triggers":
            guard value("state") != nil, let state else { return nil }
            self = .triggers(isOn: state)
        default:
            return nil
        }
    }

    /// The same, sent through the hook helper, which never opens the app:
    /// `echo '{"url":"agentisland://signal?name=build&state=on"}' | agent-island-hook link`
    init?(envelope data: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["agent"] as? String == "link",
              let text = (root["payload"] as? [String: Any])?["url"] as? String, let url = URL(string: text) else { return nil }
        self.init(url)
    }
}
