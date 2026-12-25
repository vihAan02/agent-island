import ServiceManagement
import SwiftUI

/// What is keeping the Mac awake, when it may sleep again, and the lid helper.
struct AwakePane: View {
    let model: IslandModel
    @Bindable var settings: IslandSettings
    let helper: PowerHelper

    @State private var blockers: [SleepBlockers.Blocker] = []
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var mayMoveMouse = Idle.mayMoveMouse

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding { !model.awake.sessions.isEmpty } set: { model.switchAwake($0) }) {
                    Label(model.awake.summary, systemImage: model.awake.verdict.isHolding ? "cup.and.saucer.fill" : "moon.zzz")
                }
                Picker("Switching it on", selection: $settings.awakeSwitch) {
                    ForEach(LaunchTimer.allCases.filter { $0 != .off }) { Text($0.label) }
                }
            } header: {
                Text("Keep this Mac awake")
            } footer: {
                Text("Right-click the menu bar icon, or click it with two fingers, for the same switch. The icon is filled in while this Mac is being kept awake.")
            }

            Section {
                Toggle("Every agent", isOn: Binding { model.awake.isOn("agents") } set: { model.keepAwakeForAll($0) })
                ForEach(model.awakeChoices) { choice in
                    Toggle(choice.title, isOn: Binding { choice.isOn } set: { model.keepAwake(choice.id, title: choice.title, $0) })
                }
            } header: {
                Text("Keep awake until it finishes")
            } footer: {
                Text("Each switch turns itself off two minutes after its session finishes, background agents included. The Mac stays awake until the last one is done. Every agent counts those that start meanwhile too, and gives the first one ten minutes to start. A command left running in the background counts for half an hour.")
            }

            AwakeTimerSection(model: model, settings: settings)

            Section("When Claude needs you") {
                Picker("When Claude needs you", selection: $settings.awakeWhenNeeded) {
                    ForEach(AwakePolicy.WhenNeeded.allCases) { Text($0.label(wait: settings.awakeWait)) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if settings.awakeWhenNeeded == .wait {
                    slider("Wait", value: Binding { settings.awakeWait / 60 } set: { settings.awakeWait = $0 * 60 }, in: 5...120, step: 5, unit: " min")
                }
            }

            Section {
                Toggle("Sleep until it resets", isOn: $settings.awakeSleepsAtLimit)
                LabeledContent("Auto-continue in the Claude app") { Text(model.awake.autoContinue.isOnInApp ? "On" : "Off") }
                LabeledContent("Auto-continue in a terminal") { Text(model.awake.autoContinue.isOnInTerminal ? "On" : "Off") }
            } header: {
                Text("When you hit a usage limit")
            } footer: {
                Text("If Claude carries on by itself after a limit, the lid helper wakes this Mac three minutes before the reset. Without the helper, the Mac stays awake instead. If Claude does not carry on by itself, the Mac sleeps until you come back.")
            }

            lidSection

            Section {
                slider("Stop when the battery is at", value: Binding { Double(settings.awakeBatteryFloor) } set: { settings.awakeBatteryFloor = Int($0) }, in: 5...50, step: 5, unit: "%")
                Toggle("Stop in Low Power Mode", isOn: $settings.awakeStopsInLowPower)
                Picker("Stop when this Mac is", selection: $settings.awakeHeatLimit) {
                    ForEach(Heat.allCases.dropFirst()) { Text($0.label) }
                }
            } header: {
                Text("Battery and heat")
            } footer: {
                Text("The Mac may sleep once its battery is this low or it gets this hot, whatever is keeping it awake. The battery only counts while it is in use. macOS slows a Mac down when it is hot, and more so when it is critical.")
            }

            displaySection

            awaySection

            Section {
                script("When it starts", $settings.awakeStartScript)
                script("When it ends", $settings.awakeEndScript)
            } header: {
                Text("Run a script")
            } footer: {
                Text("A shell script or an AppleScript of yours, run when this Mac starts to be kept awake and when it may sleep again. AGENT_ISLAND_AWAKE says on or off, and AGENT_ISLAND_WHY says why.")
            }

            Section {
                if blockers.isEmpty { Text("Nothing else").foregroundStyle(.secondary) }
                ForEach(blockers) { blocker in
                    LabeledContent(blocker.name) { Text(blocker.reasons.joined(separator: ", ")).lineLimit(1).truncationMode(.middle) }
                }
            } header: {
                HStack {
                    Text("What else is keeping this Mac awake")
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { blockers = SleepBlockers.current() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }

            Section {
                Toggle("Open Agent Island at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
                if let loginError { Text(loginError).foregroundStyle(IslandStyle.error) }
            } footer: {
                Text("The Mac is only kept awake while Agent Island is running.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Awake")
        .onAppear {
            blockers = SleepBlockers.current()
            helper.refresh()
        }
    }

    private var awaySection: some View {
        Section {
            Picker("Lock the screen", selection: $settings.awakeLockAfter) {
                Text("Never").tag(0.0)
                ForEach([1, 2, 5, 10, 20, 30, 60], id: \.self) { Text("After \($0) min").tag(Double($0) * 60) }
            }
            if settings.awakeLockAfter > 0 || settings.awakeWithDisplayOn && settings.awakeSaverAfter > 0 {
                removable(settings.awakeSaverExceptions, title: { "Not while \($0) is in front" }) { settings.awakeSaverExceptions[$0] = nil }
                Menu("Add an App to Leave Alone") {
                    ForEach(RunningApps.all.filter { settings.awakeSaverExceptions[$0.id] == nil }) { app in
                        Button(app.name) { settings.awakeSaverExceptions[app.id] = app.name }
                    }
                }
                .fixedSize()
            }
            Picker("Move the mouse a little", selection: $settings.awakeMoveEvery) {
                Text("Never").tag(0.0)
                ForEach([1, 2, 4, 9], id: \.self) { Text("Every \($0) min").tag(Double($0) * 60) }
            }
            if settings.awakeMoveEvery > 0, !mayMoveMouse {
                HStack {
                    Text("macOS calls this Accessibility, and has to allow it.").font(.callout).foregroundStyle(.secondary)
                    Button("Allow\u{2026}") { Idle.askToMoveMouse() }
                }
            }
            removable(settings.awakeDrives, title: { "Keep \($0) from sleeping" }) { settings.awakeDrives[$0] = nil }
            Menu("Keep a Drive from Sleeping") {
                let others = Devices.drives().filter { settings.awakeDrives[$0.id] == nil }
                if others.isEmpty { Text("No other drives") }
                ForEach(others) { drive in Button(drive.name) { settings.awakeDrives[drive.id] = drive.name } }
            }
            .fixedSize()
        } header: {
            Text("While you are away")
        } footer: {
            Text("Only while this Mac is being kept awake. The apps you leave alone get neither the screen saver nor a locked screen. A drive is kept going by writing a hidden file to it twice a minute, and deleting it again.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in mayMoveMouse = Idle.mayMoveMouse }
    }

    private func removable(_ things: [String: String], title: @escaping (String) -> String, remove: @escaping (String) -> Void) -> some View {
        ForEach(things.sorted { $0.value < $1.value }, id: \.key) { thing in
            LabeledContent(title(thing.value)) {
                Button("Remove", systemImage: "minus.circle") { remove(thing.key) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
    }

    private func script(_ title: String, _ path: Binding<String>) -> some View {
        LabeledContent(title) {
            HStack {
                PathChooser(path: path.wrappedValue, isFolder: false) { path.wrappedValue = $0 }
                if !path.wrappedValue.isEmpty {
                    Button("Remove", systemImage: "minus.circle") { path.wrappedValue = "" }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        }
    }

    private var displaySection: some View {
        Section {
            Toggle("Keep the display on too", isOn: $settings.awakeWithDisplayOn)
            if settings.awakeWithDisplayOn {
                Picker("Screen saver", selection: $settings.awakeSaverAfter) {
                    Text("Never").tag(0.0)
                    ForEach([1, 2, 5, 10, 20, 30, 60], id: \.self) { Text("After \($0) min").tag(Double($0) * 60) }
                }
            }
            Toggle("Turn the built-in display off when the lid closes", isOn: $settings.awakeDarkensLid)
        } header: {
            Text("Display")
        } footer: {
            Text("The display normally turns off by itself while the Mac stays awake. With another display connected, closing the lid leaves both alone.")
        }
    }

    private var lidSection: some View {
        Section {
            Toggle("Stay awake with the lid closed", isOn: $settings.awakeWithLidClosed)
            LabeledContent("Lid helper") {
                switch helper.state {
                case .notInstalled: Label("Not installed", systemImage: "circle.dashed").foregroundStyle(.secondary)
                case .outdated: Label("From another version", systemImage: "exclamationmark.triangle.fill").foregroundStyle(IslandStyle.question)
                case .installed: Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(IslandStyle.complete)
                }
            }
            if case .failed(let reason) = model.awake.lid { Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(IslandStyle.error) }
            if let error = helper.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(IslandStyle.error).textSelection(.enabled)
            }
            HStack {
                if helper.state != .installed {
                    Button(helper.state == .notInstalled ? "Install\u{2026}" : "Update\u{2026}", action: helper.install)
                        .buttonStyle(.borderedProminent)
                        .disabled(!helper.canInstall)
                }
                if helper.state != .notInstalled { Button("Remove\u{2026}", action: helper.uninstall).disabled(!helper.canInstall) }
                if helper.isBusy { ProgressView().controlSize(.small) }
            }
            .disabled(helper.isBusy)
        } header: {
            Text("Lid")
        } footer: {
            Text("macOS lets only an administrator keep a Mac with a closed lid awake, so that takes a small helper, and your password to install it. Without it, closing the lid still puts the Mac to sleep. A closed Mac gets warm: do not leave one working in a bag.\n\nWhile the helper keeps the Mac awake, macOS also turns down Sleep in the Apple menu. Put This Mac to Sleep, in Agent Island's own menu, does it instead.")
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: range, step: step).frame(maxWidth: 220)
            Text("\(Int(value.wrappedValue))\(unit)").monospacedDigit().frame(width: 56, alignment: .trailing)
        }
    }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

extension Heat {
    var label: String {
        switch self {
        case .normal: "Normal"
        case .warm: "Warm"
        case .hot: "Hot"
        case .critical: "Critically hot"
        }
    }
}
