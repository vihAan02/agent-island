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
        if arguments.contains("--sensors") {
            Task {
                await sensors(after: value(after: "--sensors").flatMap(Double.init) ?? 5)
                NSApp.terminate(nil)
            }
            return true
        }
        if arguments.contains("--render") {
            Task { await render(to: value(after: "--render") ?? ".") }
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

    // MARK: - Sensors

    /// `--sensors [seconds]`: prints everything the triggers go by, once, after that long.
    /// Asks for no permission.
    private static func sensors(after seconds: Double) async {
        let triggers = Triggers(), power = PowerLimits {}, sensors = Sensor.general
        _ = triggers.read(sensors, power: power.reading, now: Date())
        try? await Task.sleep(for: .seconds(seconds))
        let now = triggers.read(sensors, power: power.reading, now: Date())
        for (name, value) in Mirror(reflecting: now).children where name != "calendar" {
            print("\(name ?? ""): \(Mirror(reflecting: value).displayStyle == .optional ? Mirror(reflecting: value).children.first.map { "\($0.value)" } ?? "cannot tell" : "\(value)")")
        }
        print("audioOutputName: \(Devices.audioOutput()?.name ?? "none")")
    }

    // MARK: - Probe

    /// `--probe [seconds]`: runs the watchers with no window, and prints what they find
    /// whenever that changes. It opens the first Claude card, which looks up the plan too.
    /// With `--keep-awake`, it keeps the Mac awake for the first
    /// session that turns up. With `--until <what>`, it does so until then: `90` for that
    /// many seconds, `app:<bundle id>`, `program:<name>`, or `file:<path>`. With
    /// `--script <file>`, it runs each line of that as AppleScript told to itself, which
    /// needs no permission.
    private static func probe(_ model: IslandModel, seconds: Int) async {
        let geometry = model.geometry
        print("notch \(geometry.islandRect) \(geometry.form), circles \(Int(geometry.circleDiameter))pt, panel \(geometry.panelFrame)")
        print("hook socket: \(IslandPaths.socketPath)\nclaude hooks: \(AppEnvironment.shared.hooks.state(for: .claude))")
        print("lid \(LidWatch {}.isClosed ? "closed" : "open"), \(LidWatch.hasOtherDisplay ? "another display connected" : "no other display")")
        var last: [String] = []
        let start = Date()
        var keepsAwake = CommandLine.arguments.contains("--keep-awake")
        if let flag = CommandLine.arguments.firstIndex(of: "--until"), CommandLine.arguments.indices.contains(flag + 1) {
            let parts = CommandLine.arguments[flag + 1].split(separator: ":", maxSplits: 1).map(String.init)
            let end: AwakeSession.End = switch parts[0] {
            case "app": .app(id: parts[1], name: parts[1])
            case "program": .process(name: parts[1])
            case "file": .download(path: parts[1])
            default: .date(Date() + (Double(parts[0]) ?? 0))
            }
            Task { model.keepAwake(end) }
        }
        model.onChange = {
            let now = Date()
            if keepsAwake, let first = model.sessions.first {
                keepsAwake = false
                Task { model.keepAwake(first, true) }
            }
            let lines = [model.awake.summary] + model.bubbles.map { bubble in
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
            print(String(format: "[%.2fs] %d circle(s)", now.timeIntervalSince(start), model.bubbles.count))
            lines.forEach { print("  " + $0) }
            fflush(stdout)
        }
        model.start()
        // Only against a pretend helper, since it would put the Mac to sleep.
        if let flag = CommandLine.arguments.firstIndex(of: "--sleep-now"), CommandLine.arguments.indices.contains(flag + 1),
           let delay = Double(CommandLine.arguments[flag + 1]), PowerHelperLink.testSocket != nil {
            Task {
                try? await Task.sleep(for: .seconds(delay))
                model.awake.sleepNow()
            }
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--script"), CommandLine.arguments.indices.contains(flag + 1),
           let lines = try? String(contentsOfFile: CommandLine.arguments[flag + 1], encoding: .utf8) {
            for line in lines.split(separator: "\n") {
                try? await Task.sleep(for: .seconds(1))
                var problem: NSDictionary?
                let answer = NSAppleScript(source: "tell application \"\(Bundle.main.bundlePath)\" to \(line)")?.executeAndReturnError(&problem)
                print("script: \(line) -> \(problem?[NSAppleScript.errorMessage] ?? answer?.stringValue ?? "done")")
                fflush(stdout)
            }
        }
        try? await Task.sleep(for: .seconds(seconds))
        NSApp.terminate(nil)
    }

    // MARK: - Render

    /// Whether `--only` names a sheet, or is not there at all.
    private static func isWanted(_ name: String) -> Bool {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--only"), arguments.indices.contains(flag + 1) else { return true }
        return arguments[flag + 1].split(separator: ",").contains { $0 == name }
    }

    /// `--render <dir> [--only a,b]`: draws every state offscreen into PNG files, or only
    /// the sheets named.
    private static func render(to directory: String) async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let notched = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 662, y: 0, width: 188, height: 32), form: .realNotch)
        var geometry = notched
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
            window.setFrame(CGRect(x: -4000, y: 200, width: geometry.panelFrame.width, height: geometry.isVertical ? geometry.panelFrame.height : height), display: false)
            window.contentView = view
            view.link?.invalidate()
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            model.handle(events, now: start.addingTimeInterval(-early))
            change(model)
            view.draw(at: start.addingTimeInterval(delay), scale: window.backingScaleFactor)
            let notch = geometry.islandRect, scale = window.backingScaleFactor
            if geometry.isVertical { return await photograph(window) }
            let left = notch.minX + min(0, sides.lowerBound), right = notch.maxX + max(0, sides.upperBound)
            return await photograph(window)?.cropping(to: CGRect(x: left * scale, y: 0, width: (right - left) * scale, height: height * scale))
        }
        /// The part of a side's window next to the edge, which is the left one.
        func cropped(_ image: CGImage?, to width: CGFloat = 60) -> CGImage? { image?.cropping(to: CGRect(x: 0, y: 120, width: width * 2, height: 760)) }
        func pair(_ claude: [AgentEvent], _ thread: [CodexEvent.Kind], effort: EffortTier = .high) -> [AgentEvent] {
            [hook("c", .userPromptSubmit) { $0.effort = effort }] + claude
                + ([.turnContext(effort: effort, planMode: false), .taskStarted] + thread).map { codex("x", $0, at: start) }
        }
        func write(_ name: String, columns: Int = 2, _ scenes: @autoclosure () async -> [(String, CGImage?)]) async {
            guard isWanted(name) else { return }
            let sheet = Sheet(columns: columns, backdrop: geometry == notched ? Color(white: 0.17) : Color(white: 0.6), scenes: await scenes())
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
            let x = shown + geometry.islandRect.minX - 170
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
        /// The five hours were up long ago, and nobody has looked since.
        func reset(_ model: IslandModel) {
            model.limits[.claude]?.fiveHours?.resetsAt = start.addingTimeInterval(-8 * 3600)
            model.limits[.claude]?.readAt = start.addingTimeInterval(-13 * 3600)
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
            ("kept awake", await card(details: false, []) { model in model.keepAwake(model.sessions[0], true) }),
            ("question", await card(details: false, [hook("c", .permissionRequest) { $0.toolSummary = "Bash(git push)" }])),
            ("complete", await card(details: false, [hook("c", .stop)])), ("error", await card(details: false, [hook("c", .stopFailure) { $0.errorText = "Overloaded" }])),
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
            ("has reset", await bars("claude:a", .fiveHours) { reset($0) }), ("used up", await bars("claude:a", .week) { showUsage($0, claude: (0.42, 1)); $0.limits[.claude]?.week?.used = 1 }),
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
        // The pill, on a display that was plugged in.
        geometry = NotchGeometry(on: IslandScreen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050), isBuiltIn: false))
        await write("pill", [
            ("working", await scene(pair([], []))), ("a circle on each side", await usage(height: 62) { _ in }),
            ("a card", await usage { $0.expand("claude:a", now: start) }),
            ("a ring open", await usage { $0.expand("claude:a", now: start); $0.toggleMeter(.fiveHours, now: start) }),
            ("bars", await bars()), ("on the other side", await usage { $0.expand("codex:x", now: start) }),
            ("a bar open", await bars("claude:a", .week)), ("the last one", await bars("claude:a", .context)),
        ])
        await write("pill-emerge", columns: 3, await each([0.08, 0.14, 0.2, 0.26, 0.34, 0.45, 0.6, 0.9, 1.6]) { ("\($0)s", await scene(after: $0, pair([], []))) })
        await write("pill-down", await each([0.06, 0.12, 0.18, 0.24, 0.35, 0.6]) { delay in
            ("\(delay)s", await usage(after: 2 + delay) { $0.expand("claude:a", now: start.addingTimeInterval(2)) })
        })
        // On end, at both sides of the Mac's own display.
        for edge in [IslandEdge.right, .left] {
            geometry = NotchGeometry(IslandDock(edge: edge), on: IslandScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), isBuiltIn: true))
            await write("side-\(edge)", columns: 4, [
                ("circles", await usage { _ in }), ("an island opened", await usage { $0.toggleMeter(.fiveHours, now: start) }),
                ("a card", await usage { $0.expand("claude:a", now: start) }), ("a chat", await usage { $0.expand("codex:x", now: start); $0.setDetailsOpen(true, now: start) }),
            ])
        }
        await write("side-emerge", columns: 9, await each([0.08, 0.14, 0.2, 0.26, 0.34, 0.45, 0.6, 0.9, 1.6]) { ("\($0)s", cropped(await scene(after: $0, pair([], [])))) })
        await write("side-open", columns: 8, await each([0, 0.06, 0.12, 0.18, 0.24, 0.32, 0.45, 0.8]) { delay in
            ("\(delay)s", cropped(await usage(after: 2 + delay) { $0.toggleMeter(.week, now: start.addingTimeInterval(2)) }, to: 210))
        })
        // However much a meter has to say, the box around it fits.
        func said(_ meter: Meter, _ id: String = "claude:a", _ change: @escaping (IslandModel) -> Void = { _ in }) async -> CGImage? {
            cropped(await usage { model in
                change(model)
                model.lastOpened = id
                model.toggleMeter(meter, now: start)
            }, to: 200)
        }
        await write("side-boxes", columns: 6, [
            ("five hours", await said(.fiveHours)), ("has reset", await said(.fiveHours) { reset($0) }), ("not known", await said(.fiveHours) { $0.limits = [:] }),
            ("one week", await said(.week)), ("context", await said(.context)), ("Codex", await said(.context, "codex:x")),
        ])
        await write("side-card", columns: 4, await each([0.06, 0.12, 0.18, 0.24, 0.32, 0.45, 0.6, 0.8]) { delay in
            ("\(delay)s", await usage(after: 2 + delay) { $0.expand("claude:a", now: start.addingTimeInterval(2)) })
        })
        geometry = notched
        await film(to: directory)
        await passing(to: directory)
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
        await renderMenuIcons(to: directory)
        await renderWindow(to: directory)
        NSApp.terminate(nil)
    }

    /// The island dragged out of the notch to the right edge, on to the left one, and back up:
    /// frames for a film, 30 a second.
    private static func film(to directory: String) async {
        guard isWanted("film") else { return }
        // Where it is dropped gets saved, and that is only for the film.
        let suite = "film-\(getpid())"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = IslandModel(settings: IslandSettings(defaults: defaults)), start = Date(), size = CGSize(width: 1512, height: 982)
        let screen = IslandScreen(frame: CGRect(origin: .zero, size: size), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
                                  notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), isBuiltIn: true)
        model.screens = { [screen] }
        model.geometry = NotchGeometry(on: screen)
        model.handle(["a", "b", "c"].map { hook($0, .userPromptSubmit) } + [registry([("a", "Fix the flaky test", .high), ("b", "Smart TV software", .max), ("c", "Port the parser", .ultra)])], now: start)
        if let moved = model.arrangement.moving("claude:c", to: .right, at: 0) { model.arrangement = moved }
        model.rebuild(now: start)
        model.note(UsageLimits(fiveHours: .init(used: 0.42, resetsAt: start.addingTimeInterval(7900), length: UsageLimits.fiveHours),
                               week: .init(used: 0.73, resetsAt: start.addingTimeInterval(140_000), length: UsageLimits.week), readAt: start), for: .claude)
        let view = IslandView(model: model), window = NotchPanel()
        window.contentView = view
        view.link?.invalidate()
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        /// Where the pointer is, by the time, and whether it is down.
        let path: [(time: Double, point: CGPoint, isDown: Bool)] = [
            (2.0, CGPoint(x: 756, y: 16), true), (2.5, CGPoint(x: 900, y: 260), true), (3.1, CGPoint(x: 1380, y: 420), true), (3.3, CGPoint(x: 1450, y: 430), false),
            (5.0, CGPoint(x: 1488, y: 430), true), (5.6, CGPoint(x: 800, y: 600), true), (6.2, CGPoint(x: 90, y: 520), false),
            (8.0, CGPoint(x: 24, y: 520), true), (8.6, CGPoint(x: 400, y: 260), true), (9.1, CGPoint(x: 720, y: 60), false), (11, .zero, false),
        ]
        var isDown = false
        for frame in 0..<330 {
            let time = Double(frame) / 30, now = start.addingTimeInterval(time)
            // Twice it is picked up with a card open.
            if frame == 33 { model.expand("claude:a", now: now) }
            if frame == 129 { model.expand("claude:c", now: now) }
            if let next = path.firstIndex(where: { $0.time > time }), next > 0 {
                let (from, to) = (path[next - 1], path[next]), t = smoothstep(time, from: from.time, to: to.time)
                let point = CGPoint(x: from.point.x + (to.point.x - from.point.x) * t, y: from.point.y + (to.point.y - from.point.y) * t)
                // The desktop has its origin at the bottom left of this display.
                let desktop = CGPoint(x: point.x, y: point.y - size.height)
                if from.isDown {
                    if !isDown { model.grabBegan(at: desktop, now: now) } else { model.grabMoved(to: desktop, now: now) }
                } else if isDown {
                    model.grabEnded(at: CGPoint(x: from.point.x, y: from.point.y - size.height), now: now)
                }
                isDown = from.isDown
            }
            model.putAwayClosedCard(at: now)
            model.landIsland(at: now)
            let place = model.isAnythingOut ? model.geometry.panelFrame : model.geometry.compactFrame
            window.setFrame(place.offsetBy(dx: -8000, dy: 0), display: false)
            view.draw(at: now, scale: 2)
            // Drawn 30 times a second, and filmed at 15.
            guard frame % 2 == 0, let picture = await photograph(window),
                  let context = CGContext(data: nil, width: 756, height: 491, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            context.setFillColor(CGColor(gray: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 756, height: 491))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            // The notch is part of the screen, whatever is drawn.
            context.fill(CGRect(x: 332, y: 475, width: 92, height: 16))
            context.draw(picture, in: CGRect(x: place.minX / 2, y: place.minY / 2, width: place.width / 2, height: place.height / 2))
            save(context.makeImage(), to: String(format: "%@/film-%03d.png", directory, frame), says: false)
        }
    }

    /// The island carried around right under the notch, and let go of there. A light menu bar
    /// shows every edge, and as in a recording of the screen, there is no real notch in it.
    private static func passing(to directory: String) async {
        guard isWanted("passing") else { return }
        let suite = "passing-\(getpid())", start = Date(), size = CGSize(width: 1512, height: 982)
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let screen = IslandScreen(frame: CGRect(origin: .zero, size: size), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
                                  notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), isBuiltIn: true)
        /// Held still at one point, or let go of there and drawn a moment later.
        func scene(_ x: CGFloat, _ y: CGFloat, letGo delay: Double? = nil) async -> CGImage? {
            let model = IslandModel(settings: IslandSettings(defaults: defaults))
            model.settings.dock = IslandDock()
            model.screens = { [screen] }
            model.geometry = NotchGeometry(on: screen)
            model.handle(["a", "b", "c"].map { hook($0, .userPromptSubmit) }, now: start)
            let view = IslandView(model: model), window = NotchPanel(), end = CGPoint(x: x, y: y - size.height)
            window.contentView = view
            view.link?.invalidate()
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            model.grabBegan(at: CGPoint(x: 756, y: 16 - size.height), now: start.addingTimeInterval(3))
            for step in 1...10 { model.grabMoved(to: end, now: start.addingTimeInterval(3 + Double(step) / 5)) }
            var now = start.addingTimeInterval(5)
            if let delay {
                model.grabEnded(at: end, now: now)
                now += delay
                model.landIsland(at: now)
            }
            let place = model.isAnythingOut ? model.geometry.panelFrame : model.geometry.compactFrame
            window.setFrame(place.offsetBy(dx: -8000, dy: 0), display: false)
            view.draw(at: now, scale: 2)
            guard let picture = await photograph(window), let context = CGContext(data: nil, width: 760, height: 220, bitsPerComponent: 8, bytesPerRow: 0,
                                                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(CGColor(gray: 0.45, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 760, height: 220))
            context.setFillColor(CGColor(gray: 0.97, alpha: 1))
            context.fill(CGRect(x: 0, y: 220 - 66, width: 760, height: 66))
            context.draw(picture, in: CGRect(x: (place.minX - 566) * 2, y: 220 - (size.height - place.minY) * 2, width: place.width * 2, height: place.height * 2))
            return context.makeImage()
        }
        var scenes: [(String, CGImage?)] = []
        for (x, y) in [(756.0, 90.0), (756, 70), (715, 56), (700, 40), (735, 36), (756, 22), (800, 40), (830, 62), (860, 30)] {
            scenes.append(("held at \(Int(x)), \(Int(y))", await scene(x, y)))
        }
        for delay in [0.05, 0.1, 0.15, 0.2, 0.3, 0.45] { scenes.append(("let go at 700, 60, after \(delay)s", await scene(700, 60, letGo: delay))) }
        let renderer = ImageRenderer(content: Sheet(columns: 3, backdrop: Color(white: 0.17), scenes: scenes))
        renderer.scale = 2
        save(renderer.cgImage, to: "\(directory)/passing.png")
    }

    /// Every menu bar icon, as it is in the menu bar right now, not drawn anew.
    private static func renderMenuIcons(to directory: String) async {
        let model = AppEnvironment.shared.model, own = model.settings.menuIcon
        // Somebody's own image is left alone.
        let hasOwn = FileManager.default.fileExists(atPath: MenuIcon.ownPath)
        if !hasOwn, let paw = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: nil)?.tiffRepresentation {
            let file = FileManager.default.temporaryDirectory.appending(path: "paw-\(getpid()).tiff")
            try? paw.write(to: file)
            _ = MenuIcon.keep(file)
            try? FileManager.default.removeItem(at: file)
        }
        defer {
            model.settings.menuIcon = own
            if !hasOwn { try? FileManager.default.removeItem(atPath: MenuIcon.ownPath) }
        }
        func shown() -> NSImage? {
            func buttons(_ view: NSView?) -> [NSStatusBarButton] { (view as? NSStatusBarButton).map { [$0] } ?? view?.subviews.flatMap(buttons) ?? [] }
            return NSApp.windows.flatMap { buttons($0.contentView) }.compactMap(\.image).first
        }
        var rows: [(String, NSImage?, NSImage?)] = []
        for icon in MenuIcon.allCases {
            model.settings.menuIcon = icon
            model.follow(.end)
            try? await Task.sleep(for: .milliseconds(200))
            let idle = shown()
            model.follow(.start(minutes: nil))
            try? await Task.sleep(for: .milliseconds(200))
            rows.append((icon.title, idle, shown()))
        }
        model.follow(.end)
        let sheet = Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 14) {
            GridRow { Text("Icon"); Text("May sleep"); Text("Kept awake") }.foregroundStyle(.orange)
            ForEach(rows, id: \.0) { row in
                GridRow {
                    Text(row.0)
                    ForEach([0, 1], id: \.self) { index in
                        if let image = index == 0 ? row.1 : row.2 { Image(nsImage: image) } else { Text("none") }
                    }
                }
            }
        }
        .foregroundStyle(.white).font(.system(size: 15)).padding(24).background(Color(white: 0.13))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        save(renderer.cgImage, to: "\(directory)/menu-icons.png")
    }

    /// Each page of the main window, with sessions in every kind of state.
    private static func renderWindow(to directory: String) async {
        guard isWanted("window") else { return }
        let model = AppEnvironment.shared.model
        model.handle([
            hook("c", .userPromptSubmit), registry([("c", "Drag circles between sides", .ultra), ("d", "Fix the flaky test", .low)]),
            hook("d", .permissionRequest) { $0.toolSummary = "Bash(npm test)" }, codex("x", .discovered(cwd: "/tmp/model", title: "Choose a model")), codex("x", .taskStarted),
        ])
        model.keepAwake(model.sessions[0], true)
        // These pictures get published, and the real list says what runs on this Mac.
        let desk = AwakeTrigger(name: "At my desk", rule: Rule(conditions: [Condition(kind: .onBattery, isNot: true), Condition(kind: .displays(.atLeast, 1))]))
        let nights = AwakeTrigger(name: "Overnight renders", rule: Rule(match: .any, conditions: [
            Condition(kind: .schedule(days: Set(2...6), from: 22 * 60, to: 6 * 60)), Condition(kind: .cpu(.atLeast, percent: 90))]))
        [desk, nights].forEach(model.save)
        defer { [desk, nights].forEach(model.remove) }
        RunningApps.sample = [.init(id: "com.apple.FinalCut", name: "Final Cut Pro"), .init(id: "com.apple.iWork.Keynote", name: "Keynote")]
        model.keepAwake(.date(Date() + 3600))
        // For the pictures only: the settings of whoever runs this stay as they are.
        let own = (model.settings.awakeWithDisplayOn, model.settings.awakeSaverAfter, model.settings.awakeSaverExceptions)
        defer { (model.settings.awakeWithDisplayOn, model.settings.awakeSaverAfter, model.settings.awakeSaverExceptions) = own }
        (model.settings.awakeWithDisplayOn, model.settings.awakeSaverAfter) = (true, 600)
        model.settings.awakeSaverExceptions = ["com.apple.QuickTimePlayerX": "QuickTime Player"]
        let ownAway = (model.settings.awakeLockAfter, model.settings.awakeMoveEvery, model.settings.awakeDrives)
        defer { (model.settings.awakeLockAfter, model.settings.awakeMoveEvery, model.settings.awakeDrives) = ownAway }
        (model.settings.awakeLockAfter, model.settings.awakeMoveEvery, model.settings.awakeDrives) = (600, 240, ["a": "Backup"])
        let ownKeys = (model.settings.awakeNotifies, model.settings.awakeEndSound, model.settings.hotKeys)
        defer { (model.settings.awakeNotifies, model.settings.awakeEndSound, model.settings.hotKeys) = ownKeys }
        let all: NSEvent.ModifierFlags = [.control, .option, .command]
        (model.settings.awakeNotifies, model.settings.awakeEndSound) = (true, "Glass")
        model.settings.hotKeys = ["awake": HotKey(code: 0, flags: all, characters: "a")!, "window": HotKey(code: 34, flags: all, characters: "i")!]
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
        func span(_ days: Double, _ minutes: Double, _ causes: [String: Double], _ ending: String?) -> AwakeSpan {
            let start = noon - days * 86_400
            return AwakeSpan(startedAt: start, endedAt: start + minutes * 60, ending: ending, seconds: minutes * 60, causes: causes.mapValues { $0 * 60 })
        }
        model.awake.history.show([
            span(9, 50, ["A timer": 50], "The time is up"), span(3, 480, ["Overnight renders": 480], "Overnight renders no longer holds"),
            span(2, 95, ["Drag circles between sides": 95], "Usage limit reached. This Mac wakes at 2:27 PM, and Claude carries on"),
            span(1, 130, ["Fix the flaky test": 130, "At my desk": 60], "Fix the flaky test finished"),
            span(0, 42, ["Choose a model": 42], "The battery is at 14%"), span(-0.05, 20, ["Choose a model": 20], nil),
        ])
        SleepBlockers.sample = [.init(id: 1, name: "Music", reasons: ["Playing"]), .init(id: 2, name: "backupd", reasons: ["Backing up"])]
        let menu = NSHostingMenu(rootView: IslandMenu(model: model, hooks: AppEnvironment.shared.hooks, powerHelper: AppEnvironment.shared.powerHelper))
        try? outline(menu).write(toFile: "\(directory)/menu.txt", atomically: true, encoding: .utf8)
        for (name, conditions) in [
            ("editor", [Condition.Kind.schedule(days: Set(2...6), from: 9 * 60, to: 17 * 60), .battery(.atLeast, percent: 50), .meeting]),
            ("editor-apps", [.app(id: "com.apple.FinalCut", name: "Final Cut Pro"), .folder(path: "/Movies/Renders", minutes: 5), .signal(name: "build", minutes: 5)]),
            ("editor-devices", [.usb(Device(id: "a", name: "Studio Interface")), .bluetooth(Device(id: "", name: "")), .audioOutput(Device(id: "a", name: "Living Room")), .drive(Device(id: "a", name: "Backup"))]),
            ("editor-groups", [.onBattery, .meeting, .sound]),
            ("editor-network", [.wifi(name: "Home"), .address("192.168.1."), .traffic(.atLeast, kilobytes: 500), .port(443, isLocal: false), .vpn]),
        ] {
            var trigger = AwakeTrigger(name: "Work", rule: Rule(match: .any, conditions: conditions.map { Condition(kind: $0) }))
            if name == "editor-groups" {
                trigger.rule = Rule(conditions: Array(trigger.rule.conditions.prefix(1)), groups: [Rule(match: .any, conditions: Array(trigger.rule.conditions.dropFirst()))])
                trigger.display = true
            }
            let editor = NSWindow(contentViewController: NSHostingController(rootView: TriggerEditor(trigger: trigger, isNew: true) { _ in } remove: {}))
            // All of a long one.
            if name == "editor-groups" { editor.setContentSize(NSSize(width: 560, height: 640)) }
            editor.isReleasedWhenClosed = false
            editor.setFrameOrigin(NSPoint(x: -20_000, y: 0))
            editor.orderBack(nil)
            try? await Task.sleep(for: .milliseconds(600))
            save(await photograph(editor), to: "\(directory)/trigger-\(name).png")
            editor.close()
        }
        for section in MainSection.allCases {
            let window = MainWindowController.shared.showOutOfSight(section)
            try? await Task.sleep(for: .milliseconds(900))
            save(await photograph(window), to: "\(directory)/window-\(section.rawValue).png")
            // A page too long for the window is shown a windowful at a time.
            guard let page = longestPage(in: window.contentView), let document = page.documentView else { continue }
            let step = page.contentView.bounds.height - 110
            for (index, y) in stride(from: step, to: document.frame.height - 110, by: step).enumerated() {
                document.scroll(NSPoint(x: 0, y: y))
                save(await photograph(window), to: "\(directory)/window-\(section.rawValue)-\(index + 2).png")
            }
        }
    }

    /// The menu bar menu, written out: its items, and what is ticked, dimmed, or inside them.
    private static func outline(_ menu: NSMenu, indent: String = "") -> String {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu.items.map { item in
            if item.isSeparatorItem { return indent + "----\n" }
            let marks = (item.state == .on ? "\u{2713} " : "  ") + item.title + (item.isEnabled || item.isSectionHeader ? "" : "  (dimmed)")
            return indent + marks + "\n" + (item.submenu.map { outline($0, indent: indent + "      ") } ?? "")
        }.joined()
    }

    /// The scroll view with the most out of sight, if any has something out of sight.
    private static func longestPage(in view: NSView?) -> NSScrollView? {
        func hidden(_ page: NSScrollView) -> CGFloat { (page.documentView?.frame.height ?? 0) - page.contentView.bounds.height }
        func pages(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(pages) }
        return view.map(pages)?.filter { hidden($0) > 40 }.max { hidden($0) < hidden($1) }
    }

    /// What the window server shows for one of our own windows, which needs no permission.
    private static func photograph(_ window: NSWindow) async -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        try? await Task.sleep(for: .milliseconds(120))
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let onlyThisWindow: UInt32 = 1 << 3, withoutShadow: UInt32 = 1 << 0
        return unsafeBitCast(symbol, to: Capture.self)(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow)?.takeRetainedValue()
    }

    private static func save(_ image: CGImage?, to path: String, says: Bool = true) {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        if says { print("wrote \(path)") }
    }

    private struct Sheet: View {
        let columns: Int
        let backdrop: Color
        let scenes: [(String, CGImage?)]

        var body: some View {
            let width = scenes.compactMap { $0.1?.width }.max().map { CGFloat($0) / 2 } ?? 500
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), alignment: .topLeading), count: columns), alignment: .leading, spacing: 18) {
                ForEach(Array(scenes.enumerated()), id: \.offset) { _, scene in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scene.0).font(.system(size: 11).monospaced()).foregroundStyle(.white.opacity(0.8))
                        if let image = scene.1 { Image(decorative: image, scale: 2) }
                    }
                }
            }
            .padding(12)
            .background(backdrop)
        }
    }
}
#endif
