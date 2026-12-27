import Foundation

/// A question or a plan held open for an answer from the island.
struct PendingReply {
    var ask: PendingAsk
    /// The tool call it is, as the reducer knows it.
    var call: String?
    /// The call's input as Claude sent it, handed back with the answer.
    var toolInput: Data
    var channel: HookReplyChannel
}

/// How a message typed on a card would reach the agent right now.
enum ReplyRoute: Equatable {
    /// Pasted into the chat's own message box in the Claude app.
    case paste
    /// The turn is over and a hook is waiting to take it.
    case now
    /// The agent is busy; it goes as soon as the turn ends.
    case whenDone
    /// It cannot, for the reason given.
    case unavailable(String)
}

/// Talking back: answering questions and plans, sending messages, and the timeline.
extension IslandModel {
    /// A hook payload, with the connection it is holding open if it wants an answer.
    func handle(_ hook: HookEvent, reply: HookReplyChannel?, now: Date = Date()) {
        guard settings.isWatching(hook.kind) else {
            reply?.cancel()
            return
        }
        if hook.agentID == nil {
            switch hook.name {
            case .userPromptSubmit, .userPromptExpansion, .preToolUse, .postToolUse, .stop, .sessionEnd:
                // Claude is working again, so its last turn can no longer take a message.
                wakeChannels.removeValue(forKey: hook.id)?.cancel()
                if hook.name == .userPromptSubmit || hook.name == .stop { replyNotices[hook.id] = nil }
            default:
                break
            }
        }
        handle([.hook(hook)], now: now)
        if let reply { hold(reply, for: hook, now: now) }
    }

    /// Keeps a waiting hook when it is one the island can answer, and lets the rest go.
    private func hold(_ reply: HookReplyChannel, for hook: HookEvent, now: Date) {
        let id = hook.id
        guard hook.agentID == nil, let session = reducer.session(id: id), !session.isRetiring else { return reply.cancel() }
        switch hook.name {
        case .permissionRequest:
            guard let ask = hook.ask, let input = hook.toolInput else { return reply.cancel() }
            asks.updateValue(PendingReply(ask: ask, call: hook.toolSummary, toolInput: input, channel: reply), forKey: id)?.channel.cancel()
            picks[id] = nil
            if expandedID == id { setDetailsOpen(true, now: now) }
        case .stop where session.pid != nil:
            // Only a session the Claude registry lists is one someone is sitting at. A
            // headless `claude -p` run would otherwise wait on its last hook.
            if let queued = queuedMessages.removeValue(forKey: id) {
                finish(id, sending: .prompt(queued), over: reply, logging: queued)
            } else {
                wakeChannels[id] = reply
            }
        default:
            reply.cancel()
        }
    }

    /// Lets go of questions and plans that have been answered in the chat instead.
    func dropSettledAsks() {
        for (id, pending) in asks where !reducer.isWaiting(id, on: pending.call) {
            pending.channel.cancel()
            asks[id] = nil
        }
    }

    // MARK: Answering

    /// Answers the questions Claude asked, keyed by question text.
    func answer(_ id: String, with answers: [String: String]) {
        settle(id, logging: "Answered: \(answers.values.joined(separator: "; "))") {
            HookReply.answer(toolInput: $0, answers: answers)
        }
        picks[id] = nil
    }

    /// The answers picked so far, in the order they were offered; several are
    /// comma-separated, the way Claude's own form sends them. A typed answer goes to
    /// the first question still without one.
    func pickedAnswers(_ id: String, to questions: [AgentQuestion], typed: String? = nil) -> [String: String] {
        var answers: [String: String] = [:]
        for question in questions {
            let picked = picks[id]?[question.question] ?? []
            answers[question.question] = question.options.map(\.label).filter(picked.contains).joined(separator: ", ")
        }
        if let typed, let question = questions.first(where: { answers[$0.question] == "" }) ?? questions.first {
            answers[question.question] = typed
        }
        return answers
    }

    func approvePlan(_ id: String, acceptEdits: Bool) {
        settle(id, logging: acceptEdits ? "Approved the plan, accepting edits" : "Approved the plan") {
            HookReply.approvePlan(toolInput: $0, acceptEdits: acceptEdits)
        }
    }

    func revisePlan(_ id: String, feedback: String) {
        settle(id, logging: feedback.isEmpty ? "Asked to keep planning" : "Asked for changes: \(feedback)") { _ in
            .revisePlan(feedback: feedback)
        }
    }

    private func settle(_ id: String, logging text: String, with reply: (Data) -> HookReply?) {
        guard let pending = asks.removeValue(forKey: id), let reply = reply(pending.toolInput) else { return }
        finish(id, sending: reply, over: pending.channel, logging: text)
    }

    // MARK: Sending

    func replyRoute(for id: String) -> ReplyRoute {
        guard let session = sessions.first(where: { $0.id == id }) else { return .unavailable("This session has ended") }
        guard session.kind == .claude else { return .unavailable("Reply to Codex in the Codex app") }
        // A chat in the Claude app takes the message in its own box, busy or not:
        // Claude queues it there as if it had been typed.
        if session.host == .claudeDesktop, session.claudeAppLink != nil { return .paste }
        if wakeChannels[id]?.isOpen == true { return .now }
        return switch session.status {
        case .working, .plan, .question, .error: .whenDone
        case .complete, .idle, .waiting: .unavailable("Replies start after Claude's next turn ends")
        }
    }

    /// Sends the typed message now, or queues it until the turn ends.
    func send(_ id: String, message text: String) {
        switch replyRoute(for: id) {
        case .paste:
            guard let session = reducer.session(id: id) else { return }
            pasting.insert(id)
            replyNotices[id] = nil
            // The draft goes once the message has actually landed.
            Task { finishPaste(id, text: text, outcome: await ChatPaster.deliver(text, to: session, send: settings.pasteSends)) }
            return
        case .now:
            guard let channel = wakeChannels.removeValue(forKey: id) else { return }
            finish(id, sending: .prompt(text), over: channel, logging: text)
        case .whenDone:
            queuedMessages[id] = text
            log("Queued: \(text)", for: id)
        case .unavailable:
            return
        }
        drafts[id] = nil
    }

    /// Takes back a message that was waiting for the turn to end.
    func unqueue(_ id: String) {
        drafts[id] = queuedMessages.removeValue(forKey: id)
    }

    private func finishPaste(_ id: String, text: String, outcome: ChatPaster.Outcome) {
        pasting.remove(id)
        switch outcome {
        case .sent:
            log(text, for: id)
            drafts[id] = nil
            if expandedID == id { expand(nil) }
        case .pasted(let note):
            log("Pasted: \(text)", for: id)
            drafts[id] = nil
            replyNotices[id] = note
        case .copied(let note):
            replyNotices[id] = note
        }
    }

    private func finish(_ id: String, sending reply: HookReply, over channel: HookReplyChannel, logging text: String) {
        guard channel.send(reply) else {
            replyNotices[id] = "That didn't reach Claude. It may have been answered in the chat."
            return
        }
        log(text, for: id)
        replyNotices[id] = nil
        reducer.noteReplySent(id: id)
        rebuild()
    }

    // MARK: Timeline

    /// Keeps the timeline lines out of every event on its way to the reducer.
    func record(_ event: AgentEvent) {
        switch event {
        case .claudeTranscript(let session, .activity(let item), _):
            append(item, to: SessionReducer.claudeID(session))
        case .codex(let event):
            let id = SessionReducer.codexID(event.threadID)
            switch event.kind {
            case .message(let item): append(item, to: id)
            // They show once the rest has been read. Halfway through, a session can look long over.
            case .usage(_, let limits): keep(limits, for: .codex)
            case .toolCall(let detail): append(ActivityItem(kind: .tool, text: detail, at: event.at), to: id)
            default: break
            }
        default:
            break
        }
    }

    private func log(_ text: String, for id: String) {
        append(ActivityItem(kind: .sent, text: text, at: Date()), to: id)
    }

    private func append(_ item: ActivityItem, to id: String) {
        activity[id] = (activity[id] ?? []).suffix(79) + [item]
    }

    func forgetConversation(_ id: String) {
        asks.removeValue(forKey: id)?.channel.cancel()
        wakeChannels.removeValue(forKey: id)?.cancel()
        (queuedMessages[id], replyNotices[id], activity[id], drafts[id], picks[id]) = (nil, nil, nil, nil, nil)
    }
}
