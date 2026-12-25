import AppKit
import SwiftUI

@main
struct AgentIslandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            IslandMenu(model: AppEnvironment.shared.model, hooks: AppEnvironment.shared.hooks, powerHelper: AppEnvironment.shared.powerHelper)
        } label: {
            MenuIconLabel(model: AppEnvironment.shared.model)
            // How long the Mac is still kept awake, for those who want it there.
            if let timeLeft = AppEnvironment.shared.model.awake.timeLeft { Text(timeLeft) }
        }
    }
}

/// One place for the objects the menu, the window, and the delegate all need.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let hooks = HookManager()
    let powerHelper = PowerHelper()
    let model: IslandModel
    let hotKeys: HotKeys

    private init() {
        let model = IslandModel(settings: IslandSettings())
        self.model = model
        hotKeys = HotKeys { model.press($0) }
        // What is held already is held with the lid closed too, from then on.
        powerHelper.onChange = { model.rebuild() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panelController: PanelController?
    private var iconClicks: IconClicks?
    /// The links that opened the app, which macOS hands over before it has launched. Nil once
    /// it has.
    private var earlyLinks: [AwakeLink]? = []

    /// Posted by a second copy of the app, launched from somewhere else, asking this
    /// one to show its window before the second copy quits.
    private static let openWindow = Notification.Name("com.agentisland.app.openWindow")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments, model = AppEnvironment.shared.model

        // For scripting, and for the README.
        for (flag, install) in [("--install-hooks", true), ("--uninstall-hooks", false)] where arguments.contains(flag) {
            return changeHooks(install: install)
        }
        #if DEBUG
        if DevTools.run(arguments, model: model) { return }
        let isDemo = arguments.contains("--demo")
        #else
        let isDemo = false
        #endif

        // One copy at a time: two would fight over the hook socket.
        guard SingleInstance.acquire() else {
            NSLog("Agent Island is already running; asking it to show its window")
            DistributedNotificationCenter.default().postNotificationName(Self.openWindow, object: nil, deliverImmediately: true)
            return NSApp.terminate(nil)
        }

        panelController = PanelController(model: model)
        iconClicks = IconClicks { model.switchAwake() }
        if !isDemo {
            AppEnvironment.shared.hooks.updateInstalledHooks()
            model.start()
            AppEnvironment.shared.hotKeys.set(model.settings.hotKeys)
            // Whoever opened a link did not ask to see the app.
            if earlyLinks?.isEmpty != false { openWindowAtLaunchIfWanted() }
        }
        for link in earlyLinks ?? [] where !model.follow(link) {
            // The chats are only being found now.
            Task {
                try? await Task.sleep(for: .seconds(3))
                model.follow(link)
            }
        }
        earlyLinks = nil
        DistributedNotificationCenter.default().addObserver(forName: Self.openWindow, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MainWindowController.shared.show() }
        }
    }

    /// Opening the app from Finder, Spotlight, or the Dock while it is already running
    /// shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainWindowController.shared.show()
        return false
    }

    /// Closing the window only hides it; the island keeps running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// `agentisland://` links.
    func application(_ application: NSApplication, open urls: [URL]) {
        let links = urls.compactMap(AwakeLink.init)
        if earlyLinks == nil { links.forEach { AppEnvironment.shared.model.follow($0) } } else { earlyLinks? += links }
    }

    func applicationWillTerminate(_ notification: Notification) { AppEnvironment.shared.model.awake.stop() }

    /// A launch you asked for opens the window. A launch at login keeps to the menu bar.
    ///
    /// The very first launch opens on Hooks, so the choice about touching
    /// `~/.claude/settings.json` is made there rather than in a modal alert.
    private func openWindowAtLaunchIfWanted() {
        let launch = NSAppleEventManager.shared().currentAppleEvent
        if launch?.eventID == Self.code("oapp"), launch?.paramDescriptor(forKeyword: Self.code("prdt"))?.enumCodeValue == Self.code("lgit") { return }

        let isFirst = !UserDefaults.standard.bool(forKey: "askedAboutHooks")
        UserDefaults.standard.set(true, forKey: "askedAboutHooks")
        let needsHooks = AppEnvironment.shared.hooks.state(for: .claude) != .installed
        MainWindowController.shared.show(isFirst && needsHooks ? .hooks : .agents)
    }

    private static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    private func changeHooks(install: Bool) {
        let hooks = AppEnvironment.shared.hooks, path = HookManager.settingsPath(for: .claude)
        if install ? hooks.install(.claude) : hooks.uninstall(.claude) {
            print(install ? "Claude hooks installed in \(path)\nHook binary: \(HookManager.helperPath)" : "Claude hooks removed from \(path)")
        } else {
            print("Failed: \(hooks.errors[.claude] ?? "unknown error")")
        }
        NSApp.terminate(nil)
    }
}

/// The menu bar menu: what is running, what keeps the Mac awake, what to watch, hooks, and
/// the way into the window.
struct IslandMenu: View {
    let model: IslandModel
    let hooks: HookManager
    let powerHelper: PowerHelper

    var body: some View {
        @Bindable var settings = model.settings

        Text(model.summary)
        Button("Open Agent Island\u{2026}") { MainWindowController.shared.show(.agents) }
            .keyboardShortcut("o")
        Divider()

        AwakeMenu(model: model, helper: powerHelper)
        Divider()

        Toggle("Watch Claude Code", isOn: $settings.watchClaude)
        Toggle("Watch Codex", isOn: $settings.watchCodex)
        Picker("Circles", selection: $settings.visibility) {
            ForEach(IslandSettings.Visibility.allCases) { Text($0.label) }
        }
        Picker("Island", selection: $settings.dock.edge) {
            ForEach(IslandEdge.allCases) { Text($0.title) }
        }
        Picker("Codex Pet", selection: $settings.codexPetID) {
            ForEach(PetStore.shared.ids, id: \.self) { Text(PetStore.name(for: $0)) }
        }
        .task { await PetStore.shared.loadIDs() }
        Divider()

        ForEach(AgentKind.allCases, id: \.self, content: hookButton)
        Divider()

        Button("Quit Agent Island") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func hookButton(_ kind: AgentKind) -> some View {
        let state = hooks.state(for: kind)
        let verb = switch state {
        case .notInstalled: "Add"
        case .installed: "Remove"
        case .elsewhere: "Repair"
        }
        return Button("\(verb) \(kind.name) Hooks") {
            // A failed change opens the Hooks page, where the error is shown.
            let worked = state == .installed ? hooks.uninstall(kind) : hooks.install(kind)
            if !worked { MainWindowController.shared.show(.hooks) }
        }
    }
}
