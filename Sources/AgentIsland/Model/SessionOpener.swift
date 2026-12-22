import AppKit

/// Opens the chat a circle stands for.
///
/// Both desktop apps register a URL scheme: Claude takes
/// `claude://code/continue?session=local_<uuid>` and Codex takes `codex://threads/<id>`.
/// A terminal session has no link, so the terminal app that owns it is brought forward.
@MainActor
enum SessionOpener {
    static func open(_ session: AgentSession) {
        let link: URL? = switch session.host {
        case .claudeDesktop: session.claudeAppLink
        case .codexDesktop: URL(string: "codex://threads/\(session.nativeID)")
        case .terminal, .unknown: nil
        }
        if let link, NSWorkspace.shared.open(link) { return }
        activateOwningApp(of: session)
    }

    /// Walks up the parent chain until it hits a process that owns a visible app, or
    /// falls back to the app that usually hosts that agent.
    private static func activateOwningApp(of session: AgentSession) {
        var pid = session.pid
        for _ in 0..<8 {
            guard let candidate = pid else { break }
            if let app = NSRunningApplication(processIdentifier: candidate), app.activationPolicy == .regular {
                app.activate()
                return
            }
            pid = ProcessArgs.parentPID(of: candidate)
        }
        let app = session.kind == .claude ? IslandPaths.claudeApp : IslandPaths.codexApp
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: NSWorkspace.OpenConfiguration())
    }
}
