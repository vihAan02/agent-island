import SwiftUI

/// Notifications, sounds, and the keys that work in every app.
struct GeneralPane: View {
    @Bindable var settings: IslandSettings
    let hotKeys: HotKeys
    @State private var mayNotify = true
    @State private var refused: Set<HotKeys.Action> = []

    var body: some View {
        Form {
            Section {
                Picker("Icon", selection: $settings.menuIcon) {
                    ForEach(MenuIcon.allCases) { icon in
                        if let symbol = icon.symbol(isAwake: true) { Label(icon.title, systemImage: symbol) } else { Text(icon.title) }
                    }
                }
                if settings.menuIcon == .own {
                    HStack {
                        Button("Choose\u{2026}", action: chooseImage)
                        if let image = MenuIcon.own(isAwake: true, isPlain: settings.menuIconIsPlain) {
                            Image(nsImage: image).id(settings.menuIconVersion)
                        } else {
                            Text("None yet, so the circles stay.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("In one color, like the others", isOn: $settings.menuIconIsPlain)
                }
            } header: {
                Text("Menu bar")
            } footer: {
                Text("It is filled in while this Mac is being kept awake. An image of your own is fainter while this Mac may sleep.")
            }

            Section {
                Toggle("Show a notification", isOn: $settings.awakeNotifies)
                if settings.awakeNotifies, !mayNotify {
                    HStack {
                        Text("macOS does not let Agent Island show any yet.").font(.callout).foregroundStyle(.secondary)
                        Button("Allow\u{2026}") { Task { await allow() } }
                    }
                }
                sound("Sound when it starts", $settings.awakeStartSound)
                sound("Sound when it ends", $settings.awakeEndSound)
            } header: {
                Text("When this Mac starts or stops being kept awake")
            } footer: {
                Text("A notification says why. After a usage limit, that includes whether this Mac will wake for the reset. A trigger can have a choice of its own about notifications.")
            }

            Section {
                ForEach(HotKeys.Action.allCases) { action in
                    LabeledContent(action.title) {
                        HotKeyField(key: settings.hotKeys[action.rawValue]) { isRecording in
                            // The keys already chosen can be typed as well, to move one.
                            if isRecording { hotKeys.set([:]) } else { apply() }
                        } choose: { key in
                            for other in settings.hotKeys where other.value.isSameKey(as: key) { settings.hotKeys[other.key] = nil }
                            settings.hotKeys[action.rawValue] = key
                            apply()
                        }
                    }
                    if refused.contains(action) {
                        Text("Another app already has that key.").font(.callout).foregroundStyle(IslandStyle.error)
                    }
                }
            } header: {
                Text("Keys that work in every app")
            } footer: {
                Text("Click one, then press the keys. Escape leaves it as it was, and Delete takes it away.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
        .task { mayNotify = await Notices.isAllowed() }
        .onChange(of: settings.awakeNotifies) { if settings.awakeNotifies { Task { await allow() } } }
        .onAppear { apply() }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if MenuIcon.keep(url) { settings.menuIconVersion += 1 } else { NSSound.beep() }
    }

    private func allow() async {
        let wasRefused = await Notices.isRefused()
        mayNotify = await Notices.ask()
        if wasRefused, !mayNotify, let page = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(page) }
    }

    private func apply() { refused = hotKeys.set(settings.hotKeys) }

    private func sound(_ title: String, _ choice: Binding<String>) -> some View {
        Picker(title, selection: Binding { choice.wrappedValue } set: {
            choice.wrappedValue = $0
            Notices.play($0)
        }) {
            Text("None").tag("")
            ForEach(Notices.sounds, id: \.self) { Text($0) }
        }
    }
}

/// Shows a key, and takes the next one pressed after a click.
private struct HotKeyField: View {
    let key: HotKey?
    let record: (Bool) -> Void
    let choose: (HotKey?) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button(monitor != nil ? "Press the keys\u{2026}" : key?.words ?? "None") { monitor == nil ? start() : stop() }
            .monospacedDigit()
            .onDisappear { if monitor != nil { stop() } }
    }

    private func start() {
        record(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode, flags = event.modifierFlags, characters = event.charactersIgnoringModifiers
            MainActor.assumeIsolated { press(code, flags, characters) }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        record(false)
    }

    private func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String?) {
        let isPlain = flags.isDisjoint(with: [.command, .control, .option])
        if isPlain, code == 53 { return stop() }
        if isPlain, code == 51 || code == 117 {
            stop()
            return choose(nil)
        }
        // One that would only be typing is not taken.
        guard let key = HotKey(code: code, flags: flags, characters: characters) else { return NSSound.beep() }
        stop()
        choose(key)
    }
}
