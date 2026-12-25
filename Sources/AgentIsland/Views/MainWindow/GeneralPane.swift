import SwiftUI

/// Notifications, sounds, and the keys that work in every app.
struct GeneralPane: View {
    @Bindable var settings: IslandSettings
    let hotKeys: HotKeys
    @State private var recorder = KeyRecorder()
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
                NoticeChoice(isWanted: settings.awakeNotifies) { Toggle("Show a notification", isOn: $settings.awakeNotifies) }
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
                        Button(recorder.action == action ? "Press the keys\u{2026}" : settings.hotKeys[action.rawValue]?.words ?? "None") { record(action) }
                            .monospacedDigit()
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
        .onAppear { apply() }
        .onDisappear { if let action = recorder.action { record(action) } }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if MenuIcon.keep(url) { settings.menuIconVersion += 1 } else { NSSound.beep() }
    }

    /// Takes the next keys pressed for this one, or leaves it as it was after a second click.
    private func record(_ action: HotKeys.Action) {
        guard recorder.action != action else {
            recorder.stop()
            return apply()
        }
        // The keys already chosen can be typed as well, to move one.
        hotKeys.set([:])
        recorder.start(action) { answer in
            if case .chosen(let key) = answer {
                for other in settings.hotKeys where other.value.isSameKey(as: key) { settings.hotKeys[other.key] = nil }
                settings.hotKeys[action.rawValue] = key
            }
            apply()
        }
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

/// A choice about notifications. Has macOS ask as soon as they are wanted, and says so for as
/// long as it lets none through.
struct NoticeChoice<Choice: View>: View {
    let isWanted: Bool
    @ViewBuilder let choice: Choice
    @State private var isAllowed = true

    var body: some View {
        choice
            .task { isAllowed = await Notices.isAllowed() }
            .onChange(of: isWanted) { if isWanted { Task { await allow() } } }
        if isWanted, !isAllowed {
            HStack {
                Text("macOS does not let Agent Island show any yet.").font(.callout).foregroundStyle(.secondary)
                Button("Allow\u{2026}") { Task { await allow() } }
            }
        }
    }

    private func allow() async {
        let wasRefused = await Notices.isRefused()
        isAllowed = await Notices.ask()
        if wasRefused, !isAllowed, let page = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(page) }
    }
}
