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
    /// whenever that changes. With `--keep-awake`, it keeps the Mac awake for the first
    /// session that turns up. With `--until <what>`, it does so until then: `90` for that
    /// many seconds, `app:<bundle id>`, `program:<name>`, or `file:<path>`. With
    /// `--script <file>`, it runs each line of that as AppleScript told to itself, which
    /// needs no permission.
    private static func probe(_ model: IslandModel, seconds: Int) async {
        let geometry = model.geometry
        print("notch \(geometry.notchRect) \(geometry.hasRealNotch ? "real" : "made up"), circles \(Int(geometry.circleDiameter))pt, panel \(geometry.panelFrame)")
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
                ].compactMap(\.self).joined(separator: "  ")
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

    /// `--render <dir>`: draws every state offscreen into PNG files.
    private static func render(to directory: String) async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let geometry = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 662, y: 0, width: 188, height: 32), hasRealNotch: true)
        let start = Date()
        // Loads the pet before anything is drawn.
        _ = PetStore.shared.frame(pet: IslandSettings().codexPetID, row: 0, column: 0)
        while PetStore.shared.isLoading { try? await Task.sleep(for: .milliseconds(20)) }

        /// One moment of an island of its own, photographed in a real window out of sight.
        func scene(height: CGFloat = 62, after delay: Double = 3, early: Double = 0, _ events: [AgentEvent],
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
            return await photograph(window)
        }
        func pair(_ claude: [AgentEvent], _ thread: [CodexEvent.Kind], effort: EffortTier = .high) -> [AgentEvent] {
            [hook("c", .userPromptSubmit) { $0.effort = effort }] + claude
                + ([.turnContext(effort: effort, planMode: false), .taskStarted] + thread).map { codex("x", $0, at: start) }
        }
        func write(_ name: String, columns: Int = 2, _ scenes: [(String, CGImage?)]) {
            let sheet = Sheet(columns: columns, scenes: scenes)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            save(renderer.cgImage, to: "\(directory)/\(name).png")
        }

        write("statuses", [
            ("working", await scene(pair([], []))),
            ("question", await scene(pair([hook("c", .permissionRequest)], [.userInputRequest("?")]))),
            ("plan", await scene(pair([hook("c", .preToolUse) { $0.toolName = "ExitPlanMode" }], [.turnContext(effort: .high, planMode: true)]))),
            ("error", await scene(pair([hook("c", .stopFailure)], [.streamError("x")]))),
            ("complete", await scene(pair([hook("c", .stop)], [.taskComplete]))),
            ("complete, sweeping", await scene(after: 0.3, early: 2, pair([], [])) { $0.handle([hook("c", .stop), codex("x", .taskComplete, at: start)], now: start) }),
            ("interrupted", await scene(pair([hook("c", .interrupt)], [.turnAborted]))),
            ("slash command", await scene([hook("c", .userPromptSubmit) { $0.commandName = "review" }])),
        ])
        var sheet: [(String, CGImage?)] = []
        for effort in EffortTier.allCases { sheet.append((effort.rawValue, await scene(pair([], [], effort: effort)))) }
        write("efforts", sheet)
        sheet = []
        for delay in [0.08, 0.14, 0.2, 0.26, 0.34, 0.45, 0.6, 0.9, 1.6] { sheet.append(("\(delay)s", await scene(after: delay, pair([], [])))) }
        write("emerge", columns: 3, sheet)
        sheet = []
        for x in [40.0, 90, 150, 250, 390, 440] {
            sheet.append(("dragged to \(Int(x))", await scene(pair([], [])) { model in
                let from = model.bubbles[0].motion.restingPlace
                model.pressBegan(on: model.bubbles[0].id, at: from, now: start.addingTimeInterval(1))
                for step in 1...10 {
                    let t = Double(step) / 10
                    model.pressMoved(to: CGPoint(x: from.x + (x - from.x) * t, y: from.y), now: start.addingTimeInterval(1 + 0.05 * t))
                }
            }))
        }
        write("drag", sheet)

        func card(after delay: Double = 3, details: Bool, _ events: [AgentEvent], ask: PendingAsk? = nil, _ change: @escaping (IslandModel) -> Void = { _ in }) async -> CGImage? {
            await scene(height: details ? 500 : 170, after: delay, [hook("c", .userPromptSubmit) { $0.effort = .xhigh }, registry([("c", "Drag circles between sides", .xhigh)])] + events) { model in
                if let ask { model.asks["claude:c"] = PendingReply(ask: ask, call: nil, toolInput: Data(), channel: HookReplyChannel(fd: -1)) }
                change(model)
                model.expand("claude:c", now: start)
                if details { model.setDetailsOpen(true, animated: false, now: start) }
                for cwd in Set(model.sessions.map(\.cwd)) { model.showDiff(.ready(DiffStat(added: 128, removed: 14, files: 3)), for: cwd) }
            }
        }
        let timeline: [ActivityItem] = [
            .init(kind: .prompt, text: "Make the circles draggable to either side of the notch"),
            .init(kind: .reply, text: "I'll add a spring-driven drag, then let the arrangement decide which side a dropped circle lands on."),
            .init(kind: .tool, text: "Read(IslandModel.swift)"), .init(kind: .tool, text: "Grep(pressBegan)"),
            .init(kind: .error, text: "error: cannot use mutating member on immutable value: 'arrangement' is a 'let' constant"),
            .init(kind: .tool, text: "Edit(IslandArrangement.swift)"), .init(kind: .note, text: "Conversation compacted"),
            .init(kind: .reply, text: "All tests pass. Circles now spring to the side they are dropped on."),
        ]
        write("card", columns: 3, [
            ("pouring", await card(after: 0.12, details: false, [])), ("pouring", await card(after: 0.2, details: false, [])), ("open", await card(details: false, [])),
            ("kept awake", await card(details: false, []) { model in model.keepAwake(model.sessions[0], true) }),
            ("question", await card(details: false, [hook("c", .permissionRequest) { $0.toolSummary = "Bash(git push)" }])),
            ("complete", await card(details: false, [hook("c", .stop)])), ("error", await card(details: false, [hook("c", .stopFailure) { $0.errorText = "Overloaded" }])),
        ])
        write("details", columns: 3, [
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

    private static func save(_ image: CGImage?, to path: String) {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }

    private struct Sheet: View {
        let columns: Int
        let scenes: [(String, CGImage?)]

        var body: some View {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(500), alignment: .topLeading), count: columns), alignment: .leading, spacing: 18) {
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
