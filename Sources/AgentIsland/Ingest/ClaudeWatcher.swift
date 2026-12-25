import Foundation

/// Watches Claude Code's own files: the registry of live sessions, and the
/// transcripts of the ones that are up to something.
///
/// `~/.claude/sessions` is what finds sessions in the first place. It carries the chat
/// title, the working directory, and busy or idle. The effort comes from the process
/// arguments of the same pid, and then from each turn in the transcript.
final class ClaudeWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "island.claude", qos: .utility)
    /// Claude's list of live sessions. The real one, except in tests.
    private let list: String
    private let emit: @Sendable ([AgentEvent]) -> Void
    private var folder: DirectoryWatcher?
    private var timer: DispatchSourceTimer?
    private var follower: FileFollower!

    /// The last good reading of each registry file, since one can be caught half-written.
    private var files: [String: ClaudeRegistryEntry] = [:]
    /// Each live process, with a source that fires when it exits.
    private var processes: [Int32: (effort: EffortTier?, exit: DispatchSourceProcess)] = [:]
    private var reported: [ClaudeRegistryEntry] = []
    private static let ownFolder = IslandPaths.resolved(IslandPaths.supportDirectory)
    /// Each followed session's transcript, and the other way around.
    private var transcripts: [String: String] = [:]
    private var sessions: [String: String] = [:]
    private var models = ClaudeModels()
    private var modelsReadAt = Date.distantPast

    init(list: String = IslandPaths.claudeSessions, emit: @escaping @Sendable ([AgentEvent]) -> Void) {
        self.list = list
        self.emit = emit
        follower = FileFollower(queue: queue) { [weak self] path, lines in
            guard let self, let session = sessions[path] else { return }
            emit(lines.flatMap { line in
                let (signals, at) = ClaudeTranscript.read(line)
                return signals.map { signal in
                    var signal = signal
                    if case .context(let use) = signal { signal = .context(self.models.fill(use)) }
                    return AgentEvent.claudeTranscript(sessionID: session, signal: signal, at: at)
                }
            })
        }
        queue.async { [weak self] in
            guard let self else { return }
            folder = DirectoryWatcher(list, queue: queue) { [weak self] in self?.scan() }
            timer = queue.occasionally { [weak self] in self?.scan() }
            scan()
        }
    }

    deinit {
        timer?.cancel()
        processes.values.forEach { $0.exit.cancel() }
    }

    /// Reads every registry file and reports the current picture, if it changed.
    private func scan() {
        // The user can change a model's window at any time, though hardly ever does.
        if Date().timeIntervalSince(modelsReadAt) > 60 { (models, modelsReadAt) = (ClaudeModels.read(), Date()) }
        // A list that cannot be read right now says nothing about who has gone. Until it can,
        // only a process that has ended does.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: list)) ?? Array(files.keys)
        var current: [String: ClaudeRegistryEntry] = [:]
        // The `<pid>.<hash>.key` files next to them hold peer tokens.
        for name in names where name.hasSuffix(".json") {
            let data = FileManager.default.contents(atPath: list + "/" + name)
            guard var entry = data.flatMap(ClaudeRegistryEntry.decode) ?? files[name] else { continue }
            // The app's own look at the plan is not a chat.
            guard IslandPaths.resolved(entry.cwd) != Self.ownFolder else { continue }
            entry.isAlive = ProcessArgs.isAlive(pid: entry.pid)
            if entry.isAlive { entry.effort = process(entry.pid).effort }
            current[name] = entry
        }
        files = current

        let entries = current.values.sorted { $0.pid < $1.pid }
        let alive = Set(entries.filter(\.isAlive).map(\.pid))
        for pid in processes.keys where !alive.contains(pid) { processes.removeValue(forKey: pid)?.exit.cancel() }
        if entries != reported {
            // One that never had a circle has nobody else to say that it is over.
            let left = Set(entries.filter(\.isAlive).map(\.sessionID))
            for entry in reported where !left.contains(entry.sessionID) { forget(entry.sessionID) }
            reported = entries
            emit([.claudeRegistry(entries)])
        }

        // An idle session has nothing to say. Once busy, it stays followed.
        for entry in entries where entry.isAlive && entry.status != "idle" && transcripts[entry.sessionID] == nil {
            follow(entry.sessionID, at: Self.transcript(of: entry))
        }
    }

    /// What a process was launched with. Its arguments never change, so they are read once.
    private func process(_ pid: Int32) -> (effort: EffortTier?, exit: DispatchSourceProcess) {
        if let known = processes[pid] { return known }
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in self?.scan() }
        exit.activate()
        let process = (ProcessArgs.arguments(pid: pid).flatMap(ProcessArgs.claudeEffort), exit)
        processes[pid] = process
        return process
    }

    /// Follows the transcript a hook names, which can also be one that has moved, until
    /// the hook that says the session is over.
    func heard(_ hook: HookEvent) {
        guard hook.kind == .claude, hook.agentID == nil else { return }
        if hook.name == .sessionEnd {
            ended(session: hook.sessionID)
        } else if let path = hook.transcriptPath {
            queue.async { [weak self] in self?.follow(hook.sessionID, at: path) }
        }
    }

    /// Stops following a session that has gone.
    func ended(session: String) {
        queue.async { [weak self] in self?.forget(session) }
    }

    /// Claude Code names a new chat's transcript a little before it creates it.
    private func follow(_ session: String, at path: String, tries: Int = 20) {
        let old = transcripts[session]
        guard old != path else { return }
        guard FileManager.default.fileExists(atPath: path) else {
            if tries > 0 { queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.follow(session, at: path, tries: tries - 1) } }
            return
        }
        forget(session)
        (transcripts[session], sessions[path]) = (path, session)
        // A transcript that moved has been read already, up to where it is now.
        follower.follow(path, fromStart: old == nil)
    }

    private func forget(_ session: String) {
        guard let path = transcripts.removeValue(forKey: session) else { return }
        sessions[path] = nil
        follower.unfollow(path)
    }

    /// Transcripts live in `~/.claude/projects/<mangled cwd>/<session id>.jsonl`. A chat
    /// can move to another folder, so an existing file wins over where it ought to be.
    private static func transcript(of entry: ClaudeRegistryEntry) -> String {
        let projects = (try? FileManager.default.contentsOfDirectory(atPath: IslandPaths.claudeProjects)) ?? []
        let mangled = String(entry.cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let paths = ([mangled] + projects).map { "\(IslandPaths.claudeProjects)/\($0)/\(entry.sessionID).jsonl" }
        return paths.first { FileManager.default.fileExists(atPath: $0) } ?? paths[0]
    }
}
