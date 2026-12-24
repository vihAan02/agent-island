#if DEBUG
import AppKit
import SwiftUI

/// Tools for working on the island, in debug builds only. All of them drive the real
/// model and the real views.
@MainActor
enum DevTools {
    /// Runs the tool the arguments ask for. True when that is all there is to do.
    static func run(_ arguments: [String], model: IslandModel) -> Bool {
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        if arguments.contains("--probe") {
            Task { await probe(model, seconds: value(after: "--probe").flatMap(Int.init) ?? 6) }
            return true
        }
        if arguments.contains("--render") {
            Task { await render(to: value(after: "--render") ?? ".", only: value(after: "--only")?.split(separator: ",").map(String.init)) }
            return true
        }
        if arguments.contains("--demo") { Task { await demo(model) } }
        return false
    }

    // MARK: - Fake sessions

    private static func hook(_ session: String, _ name: HookEvent.Name, _ change: (inout HookEvent) -> Void = { _ in }) -> AgentEvent {
        var hook = HookEvent(kind: .claude, name: name, sessionID: session, cwd: FileManager.default.currentDirectoryPath)
        hook.permissionMode = "default"
        change(&hook)
        return .hook(hook)
    }

    private static func codex(_ thread: String, _ kind: CodexEvent.Kind, at: Date = Date()) -> AgentEvent {
        .codex(CodexEvent(threadID: thread, kind: kind, at: at))
    }

    private static func registry(_ sessions: [(id: String, name: String, effort: EffortTier)]) -> AgentEvent {
        .claudeRegistry(sessions.enumerated().map { index, session in
            ClaudeRegistryEntry(pid: Int32(index + 1), sessionID: session.id, cwd: FileManager.default.currentDirectoryPath, name: session.name,
                                status: "busy", entrypoint: index == 0 ? "claude-desktop" : "cli", hostSessionID: "local_\(session.id)",
                                effort: session.effort)
        })
    }

    private static let questions = [
        AgentQuestion(question: "Which database should the sync service use?", header: "Database", options: [
            .init(label: "Postgres (Recommended)", description: "Relational, and already in the stack"),
            .init(label: "SQLite", description: "One file, no server to run"),
            .init(label: "DynamoDB", description: "Serverless, pay per request"),
        ]),
    ]
    private static let plan = """
        # Drag circles between sides

        ## Steps
        1. Track presses in `IslandView`, so drags survive leaving the circle.
        2. Add `IslandArrangement.move(_:to:at:)`, refusing a full side.
        - Throw the circle with **60%** of the pointer's speed.
        - Let the others glide aside.

        ## Tests
        Cover full sides, reordering, and a throw across the notch.
        """

    /// `--demo`: walks four sessions through every status, over and over.
    private static func demo(_ model: IslandModel) async {
        let live = [("ultra", "Refactor the liquid layer", EffortTier.ultra), ("low", "Fix the flaky test", .low)]
        while !Task.isCancelled {
            let steps: [(Double, [AgentEvent])] = [
                (1, [hook("ultra", .userPromptSubmit), registry([live[0]])]),
                (2, [codex("a", .discovered(cwd: "/tmp/model", title: "Choose a model")), codex("a", .turnContext(effort: .ultra, planMode: false)), codex("a", .taskStarted)]),
                (2, [hook("low", .userPromptSubmit), registry(live)]),
                (2, [codex("b", .discovered(cwd: "/tmp/ocr", title: "Review the notebook")), codex("b", .turnContext(effort: .high, planMode: false)), codex("b", .taskStarted)]),
                (4, [hook("ultra", .permissionRequest) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(swift test)") }]),
                (4, [hook("ultra", .postToolUse) { ($0.toolName, $0.toolSummary) = ("Bash", "Bash(swift test)") }]),
                (3, [codex("a", .streamError("stream disconnected"))]),
                (3, [codex("a", .taskStarted), hook("low", .preToolUse) { $0.toolName = "ExitPlanMode" }]),
                (4, [codex("b", .userInputRequest("Which dataset should I use?")), hook("low", .preCompact) { $0.trigger = "manual" }]),
                (4, [hook("ultra", .stop), hook("low", .postCompact) { $0.trigger = "manual" }]),
                (2, [codex("a", .taskComplete), hook("low", .userPromptSubmit)]),
                (3, [hook("low", .stopFailure) { $0.errorText = "Overloaded" }]),
                (6, [hook("ultra", .sessionEnd), hook("low", .sessionEnd), codex("b", .turnAborted)]),
                (3, []),
            ]
            for (delay, events) in steps {
                try? await Task.sleep(for: .seconds(delay))
                model.handle(events)
            }
            model.sessions.forEach { model.dismiss(id: $0.id) }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    // MARK: - Probe

    /// `--probe [seconds]`: runs the watchers with no window, and prints what they find
    /// whenever that changes. It opens the first Claude card, which looks up the plan too.
    private static func probe(_ model: IslandModel, seconds: Int) async {
        let geometry = model.geometry
        print("notch \(geometry.notchRect) \(geometry.hasRealNotch ? "real" : "made up"), circles \(Int(geometry.circleDiameter))pt, panel \(geometry.panelFrame)")
        print("hook socket: \(IslandPaths.socketPath)\nclaude hooks: \(AppEnvironment.shared.hooks.state(for: .claude))")
        var last: [String] = []
        let start = Date()
        model.onChange = {
            let now = Date()
            let lines = model.bubbles.map { bubble in
                let session = bubble.session
                return [
                    bubble.side.map { "\($0.rawValue) \(bubble.rank)" } ?? "no room", session.kind.rawValue, session.status.rawValue,
                    session.isRetiring ? "(leaving)" : bubble.motion.isOut ? nil : "(tucked)", session.isRunningCommand ? "spinner" : nil,
                    model.asks[bubble.id] != nil ? "[takes an answer]" : nil, model.wakeChannels[bubble.id] != nil ? "[takes a message]" : nil,
                    "effort=\(session.effortLabel) mode=\(session.modeLabel ?? "-") repo=\(session.repo) branch=\(session.branch ?? "-")",
                    "title=\(session.displayTitle) line=\(session.statusLine)",
                    "context=\(session.context.map { "\($0.tokens)/\($0.limit) \($0.modelName ?? "?")" } ?? "-")",
                ].compactMap(\.self).joined(separator: "  ")
            } + AgentKind.allCases.flatMap { kind in
                [Meter.fiveHours, .week].compactMap { meter in
                    guard let limits = model.limits[kind] else { return nil }
                    let reading = MeterReading(meter, session: AgentSession(id: "", kind: kind), limits: limits, now: now)
                    return "\(kind.name) \(meter.name): \(reading.percent)  " + reading.lines.map { [$0.text, $0.trailing].compactMap(\.self).joined(separator: ", ") }.joined(separator: "; ")
                }
            }
            if model.expandedID == nil, let claude = model.sessions.first(where: { $0.kind == .claude && $0.pid != nil }) {
                Task { model.expand(claude.id) }
            }
            guard lines != last else { return }
            last = lines
            print(String(format: "[%.2fs] %d circle(s)", now.timeIntervalSince(start), lines.count))
            lines.forEach { print("  " + $0) }
            fflush(stdout)
        }
        model.start()
        try? await Task.sleep(for: .seconds(seconds))
        NSApp.terminate(nil)
    }

    // MARK: - Render

    /// `--render <dir> [--only a,b]`: draws every state offscreen into PNG files, or only
    /// the sheets named.
    private static func render(to directory: String, only: [String]?) async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let geometry = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 662, y: 0, width: 188, height: 32), hasRealNotch: true)
        let start = Date()
        // Loads the pet before anything is drawn.
        _ = PetStore.shared.frame(pet: IslandSettings().codexPetID, row: 0, column: 0)
        while PetStore.shared.isLoading { try? await Task.sleep(for: .milliseconds(20)) }

        /// One moment of an island of its own, photographed in a real window out of sight.
        /// The window has room for a card on both sides; `sides` says which to keep.
        func scene(height: CGFloat = 62, sides: ClosedRange<CGFloat> = -170...170, after delay: Double = 3, early: Double = 0, _ events: [AgentEvent],
                   _ change: (IslandModel) -> Void = { _ in }) async -> CGImage? {
            let model = IslandModel(settings: IslandSettings())
            model.geometry = geometry
            let view = IslandView(model: model), window = NotchPanel()
            window.setFrame(CGRect(x: -4000, y: 200, width: geometry.panelFrame.width, height: height), display: false)
            window.contentView = view
            view.link?.invalidate()
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            model.handle(events, now: start.addingTimeInterval(-early))
            change(model)
            view.draw(at: start.addingTimeInterval(delay), scale: window.backingScaleFactor)
            let notch = geometry.notchRect, scale = window.backingScaleFactor
            let left = notch.minX + min(0, sides.lowerBound), right = notch.maxX + max(0, sides.upperBound)
            return await photograph(window)?.cropping(to: CGRect(x: left * scale, y: 0, width: (right - left) * scale, height: height * scale))
        }
        func pair(_ claude: [AgentEvent], _ thread: [CodexEvent.Kind], effort: EffortTier = .high) -> [AgentEvent] {
            [hook("c", .userPromptSubmit) { $0.effort = effort }] + claude
                + ([.turnContext(effort: effort, planMode: false), .taskStarted] + thread).map { codex("x", $0, at: start) }
        }
        func write(_ name: String, columns: Int = 2, _ scenes: @autoclosure () async -> [(String, CGImage?)]) async {
            guard only?.contains(name) ?? true else { return }
            let sheet = Sheet(columns: columns, scenes: await scenes())
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            save(renderer.cgImage, to: "\(directory)/\(name).png")
        }

        await write("statuses", [
            ("working", await scene(pair([], []))),
            ("question", await scene(pair([hook("c", .permissionRequest)], [.userInputRequest("?")]))),
            ("plan", await scene(pair([hook("c", .preToolUse) { $0.toolName = "ExitPlanMode" }], [.turnContext(effort: .high, planMode: true)]))),
            ("error", await scene(pair([hook("c", .stopFailure)], [.streamError("x")]))),
            ("complete", await scene(pair([hook("c", .stop)], [.taskComplete]))),
            ("complete, sweeping", await scene(after: 0.3, early: 2, pair([], [])) { $0.handle([hook("c", .stop), codex("x", .taskComplete, at: start)], now: start) }),
            ("interrupted", await scene(pair([hook("c", .interrupt)], [.turnAborted]))),
            ("slash command", await scene([hook("c", .userPromptSubmit) { $0.commandName = "review" }])),
        ])
        /// One scene for each of a list of things.
        func each<T: Sendable>(_ list: [T], _ scene: (T) async -> (String, CGImage?)) async -> [(String, CGImage?)] {
            var scenes: [(String, CGImage?)] = []
            for item in list { scenes.append(await scene(item)) }
            return scenes
        }
        await write("efforts", await each(EffortTier.allCases) { ($0.rawValue, await scene(pair([], [], effort: $0))) })
        await write("emerge", columns: 3, await each([0.08, 0.14, 0.2, 0.26, 0.34, 0.45, 0.6, 0.9, 1.6]) { ("\($0)s", await scene(after: $0, pair([], []))) })
        // Along the strip, measured from the left end of the picture.
        await write("drag", await each([40.0, 90, 150, 250, 390, 440]) { shown in
            let x = shown + geometry.notchRect.minX - 170
            return ("dragged to \(Int(shown))", await scene(pair([], [])) { model in
                let from = model.bubbles[0].motion.restingPlace
                model.pressBegan(on: model.bubbles[0].id, at: from, now: start.addingTimeInterval(1))
                for step in 1...10 {
                    let t = Double(step) / 10
                    model.pressMoved(to: CGPoint(x: from.x + (x - from.x) * t, y: from.y), now: start.addingTimeInterval(1 + 0.05 * t))
                }
            })
        })

        func card(after delay: Double = 3, details: Bool, _ events: [AgentEvent], ask: PendingAsk? = nil, _ change: @escaping (IslandModel) -> Void = { _ in }) async -> CGImage? {
            await scene(height: details ? 500 : 170, sides: -341...20, after: delay, [hook("c", .userPromptSubmit) { $0.effort = .xhigh }, registry([("c", "Drag circles between sides", .xhigh)])] + events) { model in
                if let ask { model.asks["claude:c"] = PendingReply(ask: ask, call: nil, toolInput: Data(), channel: HookReplyChannel(fd: -1)) }
                showUsage(model)
                change(model)
                model.expand("claude:c", now: start)
                if details { model.setDetailsOpen(true, animated: false, now: start) }
                for cwd in Set(model.sessions.map(\.cwd)) { model.showDiff(.ready(DiffStat(added: 128, removed: 14, files: 3)), for: cwd) }
            }
        }
        func showUsage(_ model: IslandModel, claude: (Double, Double) = (0.42, 0.73)) {
            model.note(UsageLimits(fiveHours: .init(used: claude.0, resetsAt: start.addingTimeInterval(2.2 * 3600), length: UsageLimits.fiveHours),
                                   week: .init(used: claude.1, resetsAt: start.addingTimeInterval(39 * 3600), length: UsageLimits.week), readAt: start), for: .claude)
            model.note(UsageLimits(fiveHours: .init(used: 0.25, resetsAt: start.addingTimeInterval(4600), length: UsageLimits.fiveHours),
                                   week: .init(used: 0.4, resetsAt: start.addingTimeInterval(110 * 3600), length: UsageLimits.week), readAt: start), for: .codex)
        }
        func context(_ session: String, _ tokens: Int) -> AgentEvent {
            .claudeTranscript(sessionID: session, signal: .context(ContextUse(tokens: tokens, model: "claude-opus-5-6", size: 1_000_000)), at: start)
        }
        let timeline: [ActivityItem] = [
            .init(kind: .prompt, text: "Make the circles draggable to either side of the notch"),
            .init(kind: .reply, text: "I'll add a spring-driven drag, then let the arrangement decide which side a dropped circle lands on."),
            .init(kind: .tool, text: "Read(IslandModel.swift)"), .init(kind: .tool, text: "Grep(pressBegan)"),
            .init(kind: .error, text: "error: cannot use mutating member on immutable value: 'arrangement' is a 'let' constant"),
            .init(kind: .tool, text: "Edit(IslandArrangement.swift)"), .init(kind: .note, text: "Conversation compacted"),
            .init(kind: .reply, text: "All tests pass. Circles now spring to the side they are dropped on."),
        ]
        await write("card", columns: 3, [
            ("pouring", await card(after: 0.12, details: false, [])), ("pouring", await card(after: 0.2, details: false, [])), ("open", await card(details: false, [])),
            ("question", await card(details: false, [hook("c", .permissionRequest) { $0.toolSummary = "Bash(git push)" }])),
            ("complete", await card(details: false, [hook("c", .stop)])), ("error", await card(details: false, [hook("c", .stopFailure) { $0.errorText = "Overloaded" }])),
        ])
        await write("details", columns: 3, [
            ("a question", await card(details: true, [], ask: .questions(questions)) { $0.activity["claude:c"] = timeline }),
            ("a plan", await card(details: true, [], ask: .plan(plan)) { $0.activity["claude:c"] = timeline }),
            ("a short timeline", await card(details: true, [hook("c", .stop)]) { $0.activity["claude:c"] = Array(timeline.prefix(3)) }),
            ("a long one, and a draft", await card(details: true, []) {
                $0.activity["claude:c"] = timeline + timeline
                $0.drafts["claude:c"] = "Now make the landing a bit bouncier"
            }),
            ("queued", await card(details: true, []) { $0.queuedMessages["claude:c"] = "Then run the tests" }),
            ("several questions", await card(details: true, [], ask: .questions(questions + [
                AgentQuestion(question: "Which checks?", header: "Checks", options: [.init(label: "Lint"), .init(label: "Tests")], multiSelect: true),
            ])) { $0.picks["claude:c"] = ["Which checks?": ["Tests"]] }),
        ])
        // Three agents: two of Claude's on the left, and a Codex thread on the right.
        let several = [hook("a", .userPromptSubmit) { $0.effort = .high }, hook("b", .userPromptSubmit) { $0.effort = .max },
                       registry([("a", "Fix the flaky test", .high), ("b", "Smart TV software", .max)]), hook("b", .stopFailure) { $0.errorText = "Overloaded" },
                       context("a", 187_400), context("b", 361_000),
                       codex("x", .discovered(cwd: "/tmp/model", title: "Choose a model"), at: start), codex("x", .taskStarted, at: start),
                       codex("x", .usage(ContextUse(tokens: 105_000, model: "gpt-6.3-astra", size: 258_400, window: 258_400), nil), at: start)]
        func usage(after delay: Double = 3, height: CGFloat = 170, _ change: @escaping (IslandModel) -> Void) async -> CGImage? {
            await scene(height: height, sides: -341...341, after: delay, several) { model in
                showUsage(model)
                model.arrangement = model.arrangement.moving("codex:x", to: .right, at: 0) ?? model.arrangement
                model.rebuild(now: start)
                for session in model.sessions { model.activity[session.id] = timeline }
                for cwd in Set(model.sessions.map(\.cwd)) { model.showDiff(.ready(DiffStat(added: 128, removed: 14, files: 3)), for: cwd) }
                change(model)
            }
        }
        await write("usage", [
            ("working, fairly full", await usage { $0.expand("claude:a", now: start) }), ("about to compact", await usage { $0.expand("claude:b", now: start) }),
            ("five hours", await usage { $0.expand("claude:a", now: start); $0.toggleMeter(.fiveHours, now: start) }),
            ("one week", await usage { $0.expand("claude:a", now: start); $0.toggleMeter(.week, now: start) }),
            ("context", await usage { $0.expand("claude:b", now: start); $0.toggleMeter(.context, now: start) }),
            ("Codex", await usage { $0.expand("codex:x", now: start); $0.toggleMeter(.context, now: start) }),
            ("nothing known yet", await usage { $0.limits = [:]; $0.expand("claude:a", now: start); $0.toggleMeter(.week, now: start) }),
            ("used up", await usage { showUsage($0, claude: (1, 0.92)); $0.limits[.claude]?.fiveHours?.used = 1; $0.expand("claude:a", now: start); $0.toggleMeter(.fiveHours, now: start) }),
        ])
        // The same meters, as the settings can have them.
        func bars(after delay: Double = 3, _ id: String = "claude:a", _ meter: Meter? = nil, _ change: @escaping (IslandModel) -> Void = { _ in }) async -> CGImage? {
            await usage(after: delay) { model in
                change(model)
                model.expand(id, now: start)
                model.meterStyle = .bars
                if let meter { model.toggleMeter(meter, now: start) }
            }
        }
        await write("bars", [
            ("working, fairly full", await bars()), ("about to compact", await bars("claude:b")), ("five hours", await bars("claude:a", .fiveHours)),
            ("one week", await bars("claude:a", .week)), ("context", await bars("claude:b", .context)), ("Codex", await bars("codex:x", .context)),
            ("nothing known yet", await bars("claude:a", .week) { $0.limits = [:] }), ("coming down", await bars(after: 0.18)),
        ])
        for (name, to, height) in [("switch-side", "claude:b", 170.0), ("switch-across", "codex:x", 170), ("switch-chat", "claude:b", 500)] {
            await write(name, await each([0, 0.06, 0.12, 0.18, 0.24, 0.32, 0.45, 0.8]) { delay in
                ("\(delay)s", await usage(after: 2 + delay, height: height) { model in
                    model.expand("claude:a", now: start)
                    if height > 200 { model.setDetailsOpen(true, now: start) }
                    model.expand(to, now: start.addingTimeInterval(2))
                })
            })
        }
        await write("notch-down", await each([0.06, 0.12, 0.18, 0.24, 0.35, 0.6]) { delay in
            ("\(delay)s", await usage(after: 2 + delay) { $0.expand("claude:a", now: start.addingTimeInterval(2)) })
        })
        // A ring opens, and then another one instead.
        await write("rings", columns: 3, await each([0.06, 0.12, 0.18, 0.24, 0.32, 0.6, 1.06, 1.12, 1.18, 1.24, 1.32, 1.6]) { delay in
            ("\(delay)s", await usage(after: 3 + delay) { model in
                model.expand("claude:a", now: start)
                model.toggleMeter(.fiveHours, now: start.addingTimeInterval(3))
                if delay > 1 { model.toggleMeter(.context, now: start.addingTimeInterval(4)) }
            })
        })
        if only?.contains("window") ?? true { await renderWindow(to: directory) }
        NSApp.terminate(nil)
    }

    /// Each page of the main window, with sessions in every kind of state.
    private static func renderWindow(to directory: String) async {
        let model = AppEnvironment.shared.model
        model.handle([
            hook("c", .userPromptSubmit), registry([("c", "Drag circles between sides", .ultra), ("d", "Fix the flaky test", .low)]),
            hook("d", .permissionRequest) { $0.toolSummary = "Bash(npm test)" }, codex("x", .discovered(cwd: "/tmp/model", title: "Choose a model")), codex("x", .taskStarted),
        ])
        for section in MainSection.allCases {
            MainWindowController.shared.show(section)
            try? await Task.sleep(for: .milliseconds(900))
            guard let window = NSApp.windows.first(where: { $0.styleMask.contains(.resizable) && $0.isVisible }) else { continue }
            save(await photograph(window), to: "\(directory)/window-\(section.rawValue).png")
        }
    }

    /// What the window server shows for one of our own windows, which needs no permission.
    private static func photograph(_ window: NSWindow) async -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        try? await Task.sleep(for: .milliseconds(120))
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let onlyThisWindow: UInt32 = 1 << 3, withoutShadow: UInt32 = 1 << 0
        return unsafeBitCast(symbol, to: Capture.self)(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow)?.takeRetainedValue()
    }

    private static func save(_ image: CGImage?, to path: String) {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }

    private struct Sheet: View {
        let columns: Int
        let scenes: [(String, CGImage?)]

        var body: some View {
            let width = scenes.compactMap { $0.1?.width }.max().map { CGFloat($0) / 2 } ?? 500
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), alignment: .topLeading), count: columns), alignment: .leading, spacing: 18) {
                ForEach(Array(scenes.enumerated()), id: \.offset) { _, scene in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scene.0).font(.system(size: 11).monospaced()).foregroundStyle(.white.opacity(0.6))
                        if let image = scene.1 { Image(decorative: image, scale: 2) }
                    }
                }
            }
            .padding(12)
            .background(Color(white: 0.17))
        }
    }
}
#endif
