import Foundation
import Testing

@testable import AgentIsland

/// Prints what the reducer knows of a session whose circle was hidden after a minute.
@Test func trace() {
    let start = Date(timeIntervalSince1970: 1_800_000_000), id = SessionReducer.claudeID("s")
    var reducer = SessionReducer()
    func send(_ minute: Double, _ name: HookEvent.Name) {
        reducer.apply(.hook(HookEvent(kind: .claude, name: name, sessionID: "s")), now: start + minute * 60)
    }
    func say(_ minute: Int, _ what: String) {
        let status = reducer.session(id: id).map { $0.status.rawValue } ?? "gone"
        print("TRACE minute \(minute)  \(what.padding(toLength: 26, withPad: " ", startingAt: 0)) known as: \(status.padding(toLength: 9, withPad: " ", startingAt: 0)) circles: \(reducer.visibleSessions.count)")
    }
    send(0, .userPromptSubmit); say(0, "prompt sent")
    reducer.dismiss(id: id, now: start + 60); reducer.drop(id: id); say(1, "circle hidden")
    send(2, .permissionRequest); say(2, "asks for permission")
    send(3, .postToolUse); say(3, "allowed, works on")
    send(4, .stop); say(4, "finished")
    send(5, .userPromptSubmit); say(5, "next prompt sent")
}
