import Foundation

/// Folds every event source into the set of sessions on screen.
///
/// A value type with no UI and no timers, so the whole state machine is testable:
/// `tick` does whatever has come due, and `nextDue` says when that is.
struct SessionReducer: Sendable {
    /// How long a finished session keeps its circle before it slides back into the notch.
    var retireCompletedAfter: TimeInterval = 600
    /// How long a single failed tool call tints the ring red before returning to working.
    var errorFlashDuration: TimeInterval = 2.5
    /// A session that has said nothing at all for this long is dropped, unless Claude
    /// still lists it as running.
    var retireStaleAfter: TimeInterval = 3600
    /// A slash command, or a wait for background agents, that has gone this long
    /// without a word is taken to be over.
    var commandTimeout: TimeInterval = 900
    /// How long Claude can be idle, by its own registry, before a turn whose hooks
    /// never said it ended is taken to have been interrupted.
    var quietTimeout: TimeInterval = 2

    /// Something waiting on the user. Several agents in one session can each have one.
    private struct Request {
        /// The subagent asking, or nil for the main agent.
        var agentID: String?
        /// The tool call it is about, when that is known.
        var call: String?
        var status = AgentStatus.question
        var detail: String?
        var askedAt = Date.distantPast
    }

    /// A failed tool call showing red for a moment, and what to go back to.
    private struct Flash {
        var until: Date
        var since: Date
        var detail: String?
    }

    /// A session, and what it takes to keep its status right.
    private struct Record {
        var session: AgentSession
        /// It has delivered at least one hook. Hooks then decide its status, and the
        /// files only fill in what hooks leave out.
        var isHooked = false
        /// The Claude registry listed it last time.
        var isRegistered = false
        /// The registry has just left it out, and its circle is on its way in. A session that
        /// was only missed for a moment comes back once it is listed again.
        var isMissed = false
        /// The last registry status acted on. An entry is read again whenever any
        /// session changes, and only news counts.
        var registryStatus: String?
        /// When the effort was last heard of. Nothing older than that has a say in it.
        var effortAt = Date.distantPast
        /// When the user last sent it a message.
        var promptedAt = Date.distantPast
        var requests: [Request] = []
        /// When Claude's registry went from waiting back to busy. What was asked before then
        /// has its answer, though no hook says so until an approved command ends.
        var answeredAt: Date?
        var flash: Flash?
        var quietSince: Date?
        var awaitsBackground = false
        /// What the last turn left running when it ended.
        var leftovers = Leftovers()
        /// When a tool last ran in it, a subagent's included.
        var lastWork = Date.distantPast
        /// The usage limit that stopped it, until it gets going again.
        var limit: UsageLimit?
        /// It has done something since it was first seen here, rather than only being listed.
        var hasActed = false
        /// Hidden by the user, until they next send it a message. Its status is kept up
        /// all the same, for keeping the Mac awake.
        var dismissedAt: Date?
        /// Hidden, and done sliding into the notch.
        var isAway = false
        /// Put away for being finished rather than gone, so it can come straight back.
        var isParked = false
        /// All that its model can hold, as a hook said, which beats the list of models.
        var contextSize: Int?
        /// It was at work when its circle gave up on it for saying nothing.
        var wasAtWork = false

        var isBusy: Bool { session.status == .working || session.status == .plan }
        var isOver: Bool { session.status == .complete || session.status == .idle }

        mutating func set(_ status: AgentStatus, detail: String?, at date: Date) {
            if isParked, dismissedAt == nil { (isParked, session.isRetiring) = (false, false) }
            if session.status != status {
                session.status = status
                session.statusChangedAt = date
                session.refreshBranch()
            }
            if status != .error { limit = nil }
            (wasAtWork, hasActed) = (false, true)
            session.detail = detail
            session.lastActivity = max(session.lastActivity, date)
            quietSince = nil
            awaitsBackground = false
        }

        /// Back to work, with nothing left to answer.
        mutating func resume(at date: Date) {
            (requests, flash) = ([], nil)
            set(session.planMode ? .plan : .working, detail: nil, at: date)
        }

        /// However the turn ended, nothing it started is still running.
        mutating func finish(_ status: AgentStatus, detail: String? = nil, at date: Date) {
            (requests, flash, session.command) = ([], nil, nil)
            // Only a turn that ends well says what it leaves running. For any other, a tool
            // that runs later is the one sign of it.
            if status != .complete { leftovers.tasks = 0 }
            set(status, detail: detail, at: date)
        }

        mutating func ask(_ request: Request, at date: Date) {
            var request = request
            request.askedAt = date
            flash = nil
            requests.removeAll { $0.agentID == request.agentID && $0.call == request.call }
            requests.append(request)
            set(request.status, detail: request.detail, at: date)
        }

        /// Takes away the requests that have been answered, and goes back to work once
        /// none are left.
        mutating func settle(at date: Date, _ isAnswered: (Request) -> Bool) {
            let before = requests.count
            requests.removeAll(where: isAnswered)
            guard requests.count < before else { return }
            if let next = requests.last {
                set(next.status, detail: next.detail, at: date)
            } else {
                resume(at: date)
            }
        }

        /// Says what the agent is doing, without hiding a question or an error.
        mutating func note(_ detail: String?) {
            guard let detail else { return }
            if flash != nil {
                flash?.detail = detail
            } else if isBusy, requests.isEmpty {
                session.detail = detail
            }
        }

        mutating func setMode(plan: Bool, at date: Date) {
            session.planMode = plan
            // Old transcript lines come with old dates, and a turn's clock never runs backwards.
            let date = max(date, session.statusChangedAt)
            if isBusy, requests.isEmpty { set(plan ? .plan : .working, detail: session.detail, at: date) }
        }

        /// Notes a slash command starting, keeping the one already running if this is
        /// the same command reported twice: UserPromptExpansion, then UserPromptSubmit.
        mutating func startCommand(_ name: String, at date: Date) {
            if session.command?.name != name { session.command = SlashCommand(name: name, startedAt: date) }
        }

        /// Ends a slash command. One typed at an idle prompt leaves the session done;
        /// one that ran inside a turn hands back to the turn.
        mutating func finishCommand(_ name: String, at date: Date) {
            guard let command = session.command, command.name == name else { return }
            session.command = nil
            guard isBusy else { return }
            if command.endsTurn { finish(.complete, at: date) } else { session.detail = nil }
        }

        /// The user sent a message, which brings back a session that was put away.
        mutating func wake(at date: Date) {
            if let dismissedAt, date <= dismissedAt { return }
            (dismissedAt, isAway, isParked, session.isRetiring) = (nil, false, false, false)
        }
    }

    private var records: [String: Record] = [:]
    /// When the Mac last woke. Being silent while it slept says nothing about a session.
    private var wokeAt = Date.distantPast
    /// Insertion order, so a circle keeps its slot while others come and go.
    private(set) var order: [String] = []

    // MARK: - Reading

    /// Sessions that should have a circle, in slot order.
    var visibleSessions: [AgentSession] {
        order.compactMap { records[$0] }.filter { !$0.isAway }.map(\.session).filter { $0.status != .waiting }
    }

    func session(id: String) -> AgentSession? { records[id]?.session }

    /// How far along a session is, whether or not it has a circle. Nil once it is gone.
    func progress(of id: String) -> SessionProgress? {
        guard let record = records[id] else { return nil }
        let session = record.session
        let answeredAt = record.answeredAt ?? .distantPast
        let stage: SessionProgress.Stage = if record.requests.contains(where: { $0.call != Self.openQuestion && $0.askedAt >= answeredAt }) {
            .needsUser
        } else if !record.requests.isEmpty {
            // An approved command is running, or Codex carries on with a question open.
            .working
        } else if record.awaitsBackground {
            .over
        } else if record.isBusy || record.flash != nil || record.wasAtWork {
            .working
        } else {
            .over
        }
        return SessionProgress(stage: stage, since: record.awaitsBackground ? record.leftovers.at : session.statusChangedAt,
                               lastWork: record.lastWork, lastHeard: record.isRegistered ? nil : lastHeard(from: record), leftovers: record.leftovers,
                               limit: record.limit, isNews: record.hasActed)
    }

    /// Whether the session's main agent is still waiting on a call it asked about.
    func isWaiting(_ id: String, on call: String?) -> Bool {
        records[id]?.requests.contains { $0.agentID == nil && $0.call == call } == true
    }

    static func claudeID(_ sessionID: String) -> String { "claude:\(sessionID)" }
    static func codexID(_ threadID: String) -> String { "codex:\(threadID)" }

    // MARK: - Applying events

    mutating func apply(_ event: AgentEvent, now: Date = Date()) {
        switch event {
        case .hook(let hook): applyHook(hook, now: now)
        case .claudeRegistry(let entries): applyRegistry(entries, now: now)
        case .claudeTranscript(let id, let signal, let at): applyTranscript(signal, to: Self.claudeID(id), at: at ?? now)
        case .codex(let event): applyCodex(event)
        }
    }

    // MARK: Hooks

    private mutating func applyHook(_ hook: HookEvent, now: Date) {
        guard hook.name != .sessionEnd else { return retire(hook.id) }
        let isMain = hook.agentID == nil
        var record = records[hook.id] ?? Record(session: AgentSession(id: hook.id, kind: hook.kind, now: now))
        record.isHooked = true
        record.quietSince = nil
        record.session.lastActivity = now
        if [.postToolUse, .postToolUseFailure].contains(hook.name) { record.lastWork = now }
        if record.session.host == .unknown { record.session.host = Self.host(for: hook) }
        // A subagent's own folder, effort and mode say nothing about the session's.
        if isMain {
            record.session.setCwd(hook.cwd)
            if let path = hook.transcriptPath { record.session.transcriptPath = path }
            if let effort = hook.effort {
                record.session.setEffort(effort)
                record.effortAt = now
            }
            if let size = hook.contextSize {
                record.contextSize = size
                record.session.context?.size = size
            }
            if let mode = hook.permissionMode {
                record.session.permissionMode = mode
                record.setMode(plan: mode == "plan", at: now)
            }
        }

        switch hook.name {
        case .sessionStart, .sessionEnd:
            break

        case .userPromptSubmit, .userPromptExpansion:
            record.promptedAt = now
            record.wake(at: now)
            record.resume(at: now)
            if let name = hook.commandName {
                record.startCommand(name, at: now)
            } else if hook.name == .userPromptSubmit {
                record.session.command = nil
            }

        case .preCompact:
            // A subagent compacting its own context gets no PostCompact, and has no
            // circle of its own to show it on.
            guard isMain else { break }
            let wasBusy = record.isBusy
            if wasBusy { record.session.detail = nil } else { record.resume(at: now) }
            record.session.command = SlashCommand(name: SlashCommand.compact, startedAt: now,
                                                  endsTurn: hook.trigger.map { $0 == "manual" } ?? !wasBusy)

        case .postCompact:
            if isMain { record.finishCommand(SlashCommand.compact, at: now) }

        case .preToolUse, .permissionRequest:
            var request = Request(agentID: hook.agentID, call: hook.toolSummary, detail: hook.toolSummary)
            switch hook.toolName {
            // These two are not asking for permission: the question itself, and the
            // plan, are what is waiting.
            case "AskUserQuestion":
                record.ask(request, at: now)
            case "ExitPlanMode":
                // The plan is what the command was for; approving it starts a new stretch.
                record.session.command = nil
                (request.status, request.detail) = (.plan, "Plan ready for review")
                record.ask(request, at: now)
            case _ where hook.name == .permissionRequest:
                request.detail = hook.toolSummary.map { "Needs approval: \($0)" }
                record.ask(request, at: now)
            default:
                movedOn(&record, hook, now: now)
                record.note(hook.toolSummary)
            }

        case .postToolUse, .permissionDenied:
            movedOn(&record, hook, now: now)
            // The last thing it did is the best word on what it is doing. An answered
            // question or an approved plan is over, though.
            if hook.kind == .codex || !["ExitPlanMode", "AskUserQuestion"].contains(hook.toolName) { record.note(hook.toolSummary) }

        case .postToolUseFailure:
            guard !hook.isInterrupt else { break }
            movedOn(&record, hook, now: now)
            // One failed call in a turn that carries on. It never hides a question.
            guard record.isBusy && record.requests.isEmpty || record.flash != nil else { break }
            let flash = Flash(until: now.addingTimeInterval(errorFlashDuration),
                              since: record.flash?.since ?? record.session.statusChangedAt, detail: record.flash?.detail)
            record.set(.error, detail: hook.toolSummary ?? hook.errorText, at: now)
            record.flash = flash

        case .elicitation:
            record.ask(Request(agentID: hook.agentID, call: Self.elicitation, detail: hook.message), at: now)

        case .elicitationResult:
            record.settle(at: now) { $0.call == Self.elicitation }

        case .notification:
            switch hook.notificationType {
            case "permission_prompt", "worker_permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                // The question itself usually got here first, and says more.
                if record.requests.isEmpty { record.ask(Request(detail: hook.message), at: now) }
            case "elicitation_complete", "elicitation_response":
                record.settle(at: now) { $0.call == Self.elicitation }
            default:
                break
            }

        case .stop:
            record.leftovers = Leftovers(tasks: hook.backgroundAgents + hook.backgroundTasks - hook.backgroundShells,
                                         shells: hook.backgroundShells, wakeups: hook.wakeups, at: now)
            if hook.backgroundAgents > 0 {
                // Claude goes back to work on its own when they finish.
                record.session.command = nil
                record.resume(at: now)
                record.session.detail = "Waiting for \(Self.count(hook.backgroundAgents, "background agent"))"
                record.awaitsBackground = true
            } else {
                let left = hook.backgroundTasks
                record.finish(.complete, detail: left == 0 ? nil : "Done \u{00B7} \(Self.count(left, "task")) still running", at: now)
            }

        case .stopFailure:
            record.finish(.error, detail: hook.errorText, at: now)

        case .interrupt:
            record.finish(.idle, at: now)
        }
        store(record)
    }

    /// The agent has got past whatever it was waiting on: a tool ran, or was denied.
    private func movedOn(_ record: inout Record, _ hook: HookEvent, now: Date) {
        record.settle(at: now) { request in
            if let finished = hook.finishedAgent, request.agentID == finished { return true }
            guard let call = request.call else { return true }
            guard request.agentID == hook.agentID, call != Self.elicitation else { return false }
            // Calls run side by side, so only the very call that asked settles it. A
            // subagent's refusals are not reported, so its next call has to do, or its end.
            return hook.agentID != nil || hook.toolSummary == nil || hook.toolSummary == call || hook.batched.contains(call)
                || hook.name == .preToolUse
        }
        guard hook.agentID == nil, record.flash == nil else { return }
        // Work after an error, or well after a turn ended, is a turn that began without
        // a prompt: a retry, or background work reporting back.
        if record.session.status == .error
            || record.wasAtWork
            || record.isOver && now.timeIntervalSince(record.session.statusChangedAt) > 1 {
            record.resume(at: now)
        }
    }

    private static let elicitation = "elicitation"

    private static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    private static func host(for hook: HookEvent) -> AgentHost {
        if hook.kind == .codex { return .codexDesktop }
        if hook.env["__CFBundleIdentifier"]?.contains("anthropic") == true { return .claudeDesktop }
        return hook.env["TERM_PROGRAM"] ?? hook.env["TERM"] == nil ? .unknown : .terminal
    }

    // MARK: Claude session registry

    private mutating func applyRegistry(_ entries: [ClaudeRegistryEntry], now: Date) {
        let live = entries.filter(\.isAlive)
        let ids = Set(live.map { Self.claudeID($0.sessionID) })
        // Anything the registry listed and has now dropped is gone: the process exited.
        // Sessions it never listed, such as headless runs known only from hooks, end
        // with their own SessionEnd or go stale.
        for id in order where records[id]?.isRegistered == true && !ids.contains(id) { unlist(id) }
        // A crash leaves its file behind, and the chat may be open in a new process since.
        for id in entries.filter({ !$0.isAlive }).map({ Self.claudeID($0.sessionID) }) where !ids.contains(id) { unlist(id) }

        for entry in live {
            let id = Self.claudeID(entry.sessionID)
            var record = records[id] ?? Record(session: AgentSession(id: id, kind: .claude, now: now))
            record.session.pid = entry.pid
            record.session.host = entry.host
            if let host = entry.hostSessionID { record.session.hostSessionID = host }
            if !record.isHooked { record.session.setCwd(entry.cwd) }
            if let name = entry.name, !name.isEmpty { record.session.title = name }
            if record.isMissed { (record.isMissed, record.session.isRetiring) = (false, false) }
            // The launch arguments are the oldest word on the effort, of this run at least. They
            // are the only word on ultracode, though, which turns report as plain xhigh.
            if !record.isRegistered, let effort = entry.effort {
                if record.effortAt <= entry.startedAt ?? .distantPast || (effort == .ultra && record.session.effort == .xhigh) {
                    record.session.setEffort(effort)
                }
                record.effortAt = max(record.effortAt, entry.startedAt ?? entry.statusUpdatedAt ?? .distantPast)
            }
            record.isRegistered = true

            let status = "\(entry.status) \(entry.statusUpdatedAt?.timeIntervalSince1970 ?? 0)"
            if status != record.registryStatus {
                if entry.status == "waiting" {
                    record.answeredAt = nil
                } else if entry.status == "busy", record.registryStatus?.hasPrefix("waiting") == true {
                    record.answeredAt = entry.statusUpdatedAt
                }
                record.registryStatus = status
                applyRegistryStatus(entry, to: &record, now: now)
            }
            store(record)
        }
    }

    private func applyRegistryStatus(_ entry: ClaudeRegistryEntry, to record: inout Record, now: Date) {
        let at = entry.statusUpdatedAt ?? now, wasHidden = record.dismissedAt != nil
        if let prompted = entry.promptedAt { record.promptedAt = max(record.promptedAt, prompted) }
        if let prompted = entry.promptedAt ?? (entry.status == "busy" ? at : nil), wasHidden {
            record.wake(at: prompted)
        }
        let isBack = wasHidden && record.dismissedAt == nil
        record.quietSince = nil

        switch entry.status {
        case "busy" where !record.isHooked || record.session.status == .waiting || isBack:
            if !record.isBusy || !record.requests.isEmpty { record.resume(at: at) }
        case "waiting" where !record.isHooked && record.requests.isEmpty:
            record.ask(Request(detail: entry.waitingFor == "permission prompt" ? "Needs your approval" : nil), at: at)
        case "idle" where record.isBusy || !record.requests.isEmpty:
            if !record.isHooked {
                record.finish(.complete, at: at)
            } else if !record.awaitsBackground, let since = entry.statusUpdatedAt, since > record.session.statusChangedAt {
                // Stop says so when a turn ends well. An interrupted one can say nothing.
                record.quietSince = now
            }
        case "idle":
            // It died at work, and its chat is open again.
            record.wasAtWork = false
        default:
            break
        }
    }

    // MARK: Claude transcript

    private mutating func applyTranscript(_ signal: TranscriptSignal, to id: String, at: Date) {
        guard var record = records[id] else { return }
        // The first read of a transcript replays its past. Whatever was written before
        // the session got to where it is now is old news.
        let isNews = at > record.session.statusChangedAt

        switch signal {
        case .activity:
            // The timeline is the app's to keep; it changes nothing about the session.
            return
        case .effort(let tier):
            guard at >= record.effortAt else { return }
            record.session.setEffort(tier)
            record.effortAt = at
        case .permissionMode(let mode):
            record.session.permissionMode = mode
            record.setMode(plan: mode == "plan", at: at)
        case .assistantActivity:
            record.session.lastActivity = max(record.session.lastActivity, at)
            if record.isOver, at.timeIntervalSince(record.session.statusChangedAt) > 1 { record.resume(at: at) }
        case .askingQuestion(let text):
            if isNews, !record.isHooked { record.ask(Request(call: "", detail: text), at: at) }
        case .planReady:
            if isNews, !record.isHooked { record.ask(Request(call: "", status: .plan, detail: "Plan ready for review"), at: at) }
        case .toolFinished(let rejected):
            // No hook says that the user turned a call down in Claude itself.
            if isNews, rejected || !record.isHooked { record.settle(at: at) { $0.agentID == nil } }
        case .interrupted:
            // Claude can go idle in the registry a moment before it writes this down. The next
            // message can be on its way by then too, and that one was not interrupted.
            if at > record.session.statusChangedAt.addingTimeInterval(-2), at > record.promptedAt, record.session.status != .waiting {
                record.finish(.idle, at: at)
            }
        case .apiError(let text):
            // A limit says so in the signal right after this one.
            record.limit = nil
            // Without hooks, Claude's list can say that it stopped a moment before this says why.
            if isNews || record.session.status == .error || record.isOver && at > record.session.statusChangedAt.addingTimeInterval(-2) { record.finish(.error, detail: text, at: at) }
        case .usageLimit(let limit):
            if record.session.status == .error { record.limit = limit }
        case .context(var use):
            // Compacting says how much is left, and not of what.
            if use.model == nil, let known = record.session.context { (use.model, use.size, use.window) = (known.model, known.size, known.window) }
            if let size = record.contextSize { use.size = size }
            record.session.context = use
        case .commandFinished(let name):
            guard let command = record.session.command, at > command.startedAt else { return }
            record.finishCommand(name, at: at)
        }
        store(record)
    }

    // MARK: Codex

    private mutating func applyCodex(_ event: CodexEvent) {
        let id = Self.codexID(event.threadID), at = event.at
        var record = records[id] ?? Record(session: AgentSession(id: id, kind: .codex, now: at))
        record.session.host = .codexDesktop
        record.session.lastActivity = max(record.session.lastActivity, at)

        /// The agent is getting on with it: a question or an error is behind it. This
        /// never restarts a finished turn, since Codex keeps writing after one ends.
        func carryOn() {
            guard at >= record.session.statusChangedAt else { return }
            record.settle(at: at) { $0.call != Self.openQuestion }
            if record.session.status == .waiting || record.session.status == .error, record.flash == nil { record.resume(at: at) }
        }

        switch event.kind {
        case .discovered(let cwd, let title):
            record.session.setCwd(cwd)
            if let title, !title.isEmpty { record.session.title = title }
        case .turnContext(let effort, let planMode, let sandbox):
            if let effort { record.session.setEffort(effort) }
            if let sandbox { record.session.permissionMode = sandbox }
            record.setMode(plan: planMode, at: at)
        case .taskStarted:
            record.wake(at: at)
            record.resume(at: at)
        case .taskComplete:
            record.finish(.complete, at: at)
        case .turnAborted:
            record.finish(.idle, at: at)
        case .approvalRequest(let detail):
            record.ask(Request(call: detail, detail: detail.map { "Needs approval: \($0)" }), at: at)
        case .userInputRequest(let detail):
            record.ask(Request(call: "", detail: detail), at: at)
        case .openQuestion(let detail):
            record.ask(Request(call: Self.openQuestion, detail: detail), at: at)
        case .streamError(let text):
            record.finish(.error, detail: text, at: at)
        case .activity:
            carryOn()
        case .toolCall(let detail):
            carryOn()
            record.note(detail)
        case .usage(let context, _):
            if let context { record.session.context = context }
        case .message(let item):
            if item.kind == .prompt { record.settle(at: at) { $0.call == Self.openQuestion } }
        }
        store(record)
    }

    private static let openQuestion = "open question"

    // MARK: - Time

    private func lastHeard(from record: Record) -> Date { max(record.session.lastActivity, wokeAt) }

    /// The Mac woke from sleep, which nothing could be heard through.
    mutating func noteWake(at date: Date = Date()) { wokeAt = date }

    private enum Due { case flashOver, interrupted, silent, stale, done }

    private func due(_ record: Record) -> [(at: Date, what: Due)] {
        let session = record.session
        guard !session.isRetiring, session.status != .waiting else { return [] }
        var due: [(Date, Due)] = []
        if let flash = record.flash { due.append((flash.until, .flashOver)) }
        if let since = record.quietSince { due.append((since.addingTimeInterval(quietTimeout), .interrupted)) }
        if session.command != nil || record.awaitsBackground {
            due.append((lastHeard(from: record).addingTimeInterval(commandTimeout), .silent))
        }
        // One that is out of sight has nowhere to go.
        guard !record.isAway else { return due }
        if record.isOver { due.append((session.statusChangedAt.addingTimeInterval(retireCompletedAfter), .done)) }
        if !record.isRegistered || session.status == .error {
            due.append((lastHeard(from: record).addingTimeInterval(retireStaleAfter), .stale))
        }
        return due
    }

    /// When `tick` next has something to do.
    var nextDue: Date? { records.values.flatMap { due($0).map(\.at) }.min() }

    /// Does whatever has come due. Returns the ids that started retiring.
    @discardableResult
    mutating func tick(now: Date = Date()) -> [String] {
        var retired: [String] = []
        for id in order {
            guard var record = records[id] else { continue }
            for (at, what) in due(record) where at <= now {
                switch what {
                case .flashOver:
                    let flash = record.flash
                    record.resume(at: now)
                    record.session.detail = flash?.detail
                    // The turn was never really interrupted, so its clock runs on.
                    if let since = flash?.since { record.session.statusChangedAt = since }
                case .interrupted:
                    record.finish(.idle, at: now)
                case .silent:
                    if record.awaitsBackground {
                        record.finish(.complete, at: now)
                    } else if let name = record.session.command?.name {
                        record.finishCommand(name, at: now)
                    }
                case .stale, .done:
                    record.isParked = true
                    record.session.isRetiring = true
                    if !retired.contains(id) { retired.append(id) }
                }
            }
            records[id] = record
        }
        return retired
    }

    // MARK: - From the island

    /// The user answered, or sent a message, from the island. Claude is back at work,
    /// though a message that wakes it arrives with no UserPromptSubmit to say so.
    mutating func noteReplySent(id: String, now: Date = Date()) {
        guard records[id]?.session.isRetiring == false else { return }
        records[id]?.resume(at: now)
    }

    /// Hides a session until the user next sends it a message.
    mutating func dismiss(id: String, now: Date = Date()) {
        records[id]?.dismissedAt = now
        records[id]?.session.isRetiring = true
    }

    /// Removes a retiring session once its animation has played. One that is only put
    /// away keeps what is known about it, ready to come back.
    mutating func drop(id: String) {
        guard var record = records[id], record.isParked || record.dismissedAt != nil else {
            records[id] = nil
            order.removeAll { $0 == id }
            return
        }
        record.session.isRetiring = false
        if record.dismissedAt != nil {
            record.isAway = true
        } else {
            record.wasAtWork = (record.isBusy || record.flash != nil) && record.quietSince == nil
            record.session.status = .waiting
        }
        record.isParked = false
        records[id] = record
    }

    /// Sends every session of one kind back into the notch, as when watching it is
    /// switched off.
    mutating func retireAll(kind: AgentKind) {
        for id in order where records[id]?.session.kind == kind { retire(id) }
    }

    /// Drops the sessions of one kind that are already on their way out, so a fresh
    /// scan can bring them straight back rather than landing on a retiring session.
    mutating func dropRetiring(kind: AgentKind) {
        for id in order where records[id]?.session.kind == kind && records[id]?.session.isRetiring == true { drop(id: id) }
    }

    private mutating func store(_ record: Record) {
        let id = record.session.id
        if records[id] == nil { order.append(id) }
        records[id] = record
    }

    /// The registry has dropped a session, for good as far as anyone can tell.
    private mutating func unlist(_ id: String) {
        let isHidden = records[id]?.dismissedAt != nil
        retire(id)
        records[id]?.isRegistered = false
        records[id]?.isMissed = !isHidden
    }

    /// The session is gone for good, hidden or not.
    private mutating func retire(_ id: String) {
        guard let record = records[id] else { return }
        records[id]?.dismissedAt = nil
        records[id]?.isParked = false
        // Nobody would see it leave.
        if record.session.status == .waiting || record.isAway { drop(id: id) } else { records[id]?.session.isRetiring = true }
    }
}
