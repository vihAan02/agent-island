import Foundation

/// What an `agentisland://` link asks for. Any app or web page can open one, so a link can
/// do nothing that matters beyond keeping the Mac awake or letting it sleep.
enum AwakeLink: Equatable, Sendable {
    /// `agentisland://signal?name=build&state=on`
    case signal(name: String, isOn: Bool)

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "agentisland", let link = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? { link.queryItems?.first { $0.name.lowercased() == name }?.value }
        switch link.host?.lowercased() {
        case "signal":
            guard let name = value("name")?.trimmingCharacters(in: .whitespaces), (1...100).contains(name.count),
                  let isOn = ["on": true, "off": false][value("state")?.lowercased() ?? "on"] else { return nil }
            self = .signal(name: name, isOn: isOn)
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
