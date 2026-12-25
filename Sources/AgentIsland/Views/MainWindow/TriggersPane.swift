import SwiftUI
import UniformTypeIdentifiers

/// The user's triggers: what each goes by, and whether it holds right now.
struct TriggersPane: View {
    let model: IslandModel
    @State private var editing: AwakeTrigger?

    private var triggers: Triggers { model.awake.triggers }

    var body: some View {
        @Bindable var settings = model.settings

        Group {
            if triggers.all.isEmpty {
                ContentUnavailableView {
                    Label("No Triggers", systemImage: "bolt.slash")
                } description: {
                    Text("A trigger keeps this Mac awake by itself, for as long as something is so: a meeting is on, a drive is connected, a build is running.")
                } actions: {
                    Button("Add a Trigger\u{2026}") { editing = AwakeTrigger() }
                }
            } else {
                Form {
                    Section {
                        ForEach(triggers.all) { trigger in
                            TriggerRow(trigger: trigger, state: state(of: trigger)) { model.save($0) } edit: { editing = trigger }
                        }
                    } footer: {
                        Text("Battery, heat, and Low Power Mode limits on the Awake page hold triggers back too.")
                    }
                    Section {
                        Toggle("Pause all triggers", isOn: Binding { triggers.isPaused } set: { model.pauseTriggers($0) })
                        Picker("After you end one yourself", selection: $settings.awakeRestartAfter) {
                            Text("Wait until it stops being so").tag(0.0)
                            ForEach([5, 15, 30, 60, 120], id: \.self) { Text("Let it start again after \($0) min").tag(Double($0) * 60) }
                        }
                    }
                }
                .formStyle(.grouped)
                .toolbar { Button("Add a Trigger", systemImage: "plus") { editing = AwakeTrigger() } }
            }
        }
        .navigationTitle("Triggers")
        .sheet(item: $editing) { trigger in
            TriggerEditor(trigger: trigger, isNew: !triggers.all.contains { $0.id == trigger.id }) { model.save($0) } remove: { model.remove(trigger) }
        }
    }

    private func state(of trigger: AwakeTrigger) -> TriggerRow.State {
        if !trigger.isOn || triggers.isPaused { return .off }
        if let ended = triggers.heldBack[trigger.id] {
            return .ended(until: model.settings.awakeRestartAfter > 0 ? ended + model.settings.awakeRestartAfter : nil)
        }
        return triggers.met.contains(trigger.id) ? .holding : .waiting
    }
}

private struct TriggerRow: View {
    enum State: Equatable {
        case off, waiting, holding
        /// By hand. With no date, until its rule has let go.
        case ended(until: Date?)
    }

    let trigger: AwakeTrigger
    let state: State
    let save: (AwakeTrigger) -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: state == .holding ? "bolt.fill" : "bolt")
                .foregroundStyle(state == .holding ? AnyShapeStyle(IslandStyle.complete) : AnyShapeStyle(.secondary))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(trigger.name.isEmpty ? "Trigger" : trigger.name)
                Text(trigger.rule.words).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if case .ended(let until) = state {
                    Text(until.map { "Ended by you. It can start again at \($0.formatted(date: .omitted, time: .shortened))." }
                        ?? "Ended by you. It can start again once this has stopped being so.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Edit\u{2026}", action: edit)
            Toggle("On", isOn: Binding { trigger.isOn } set: { isOn in
                var changed = trigger
                changed.isOn = isOn
                save(changed)
            })
            .labelsHidden()
        }
        .accessibilityElement(children: .contain)
    }
}

/// Changes one trigger. Nothing takes effect until it is saved.
struct TriggerEditor: View {
    @State var trigger: AwakeTrigger
    let isNew: Bool
    let save: (AwakeTrigger) -> Void
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section { TextField("Name", text: $trigger.name, prompt: Text("Work hours")) }
                RuleSection(rule: $trigger.rule, title: "Keep this Mac awake while")
                ForEach($trigger.rule.groups) { $group in
                    RuleSection(rule: $group, title: trigger.rule.match == .all ? "And" : "Or") { trigger.rule.groups.removeAll { $0.id == group.id } }
                }
                Section("While it keeps this Mac awake") {
                    Picker("Display", selection: $trigger.display) {
                        Text("As on the Awake page").tag(Bool?.none)
                        Text("Stays on").tag(Bool?.some(true))
                        Text("May turn off").tag(Bool?.some(false))
                    }
                    NoticeChoice(isWanted: trigger.notifies == true) {
                        Picker("Notification", selection: $trigger.notifies) {
                            Text("As on the General page").tag(Bool?.none)
                            Text("Show").tag(Bool?.some(true))
                            Text("Do not show").tag(Bool?.some(false))
                        }
                    }
                    if trigger.display != false {
                        Picker("Screen saver", selection: $trigger.saverAfter) {
                            Text("As on the Awake page").tag(TimeInterval?.none)
                            Text("Never").tag(TimeInterval?.some(0))
                            ForEach([1, 2, 5, 10, 20, 30, 60], id: \.self) { Text("After \($0) min").tag(TimeInterval?.some(Double($0) * 60)) }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if !isNew { Button("Delete", role: .destructive) { remove(); dismiss() } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    trigger.rule = trigger.rule.pruned
                    if trigger.name.trimmingCharacters(in: .whitespaces).isEmpty { trigger.name = trigger.rule.all.first?.kind.title ?? "" }
                    save(trigger)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trigger.rule.all.isEmpty || !trigger.rule.all.allSatisfy(\.isComplete))
            }
            .padding(14)
        }
        .frame(width: 560)
        .frame(minHeight: 460)
    }
}

/// The conditions of a rule, and a menu to add more. One that is a group in another can be
/// taken out of it.
private struct RuleSection: View {
    @Binding var rule: Rule
    let title: String
    var remove: (() -> Void)?

    var body: some View {
        Section {
            if rule.conditions.count + rule.groups.count > 1 {
                Picker("Match", selection: $rule.match) {
                    Text("All of these are so").tag(Rule.Match.all)
                    Text("Any of these is so").tag(Rule.Match.any)
                }
            }
            ForEach($rule.conditions) { $condition in
                HStack(alignment: .top) {
                    ConditionRow(condition: $condition)
                    Button("Remove", systemImage: "minus.circle") { rule.conditions.removeAll { $0.id == condition.id } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                Menu("Add a Condition") {
                    ForEach(Condition.Kind.menu, id: \.title) { group in
                        Menu(group.title) {
                            ForEach(group.kinds, id: \.title) { kind in Button(kind.title) { rule.conditions.append(Condition(kind: kind)) } }
                        }
                    }
                }
                .fixedSize()
                Spacer()
                if let remove {
                    Button("Remove Group", role: .destructive, action: remove)
                } else {
                    // Judged by itself, so usually the other way around.
                    Button("Add a Group") { rule.groups.append(Rule(match: rule.match == .all ? .any : .all)) }
                }
            }
        } header: {
            Text(title)
        }
    }
}

/// One condition, with what can be set about it.
private struct ConditionRow: View {
    @Binding var condition: Condition
    @State private var mayReadCalendar = Meetings.isAllowed
    @State private var mayUseBluetooth = Devices.mayUseBluetooth
    @State private var mayReadWiFi = Network.mayReadWiFi

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(condition.kind.title) { settings }
            if case .meeting = condition.kind, !mayReadCalendar {
                HStack {
                    Text("Agent Island has to see your calendars for this.").font(.callout).foregroundStyle(.secondary)
                    Button("Allow\u{2026}") { Task { mayReadCalendar = await Meetings.ask() } }
                }
            }
            if case .wifi = condition.kind, !mayReadWiFi {
                HStack {
                    Text("macOS wants Agent Island to have your location for this.").font(.callout).foregroundStyle(.secondary)
                    Button("Allow\u{2026}") { Task { mayReadWiFi = await LocationPermission.ask() } }
                }
            }
            if case .bluetooth = condition.kind, !mayUseBluetooth {
                HStack {
                    Text("Agent Island has to use Bluetooth for this.").font(.callout).foregroundStyle(.secondary)
                    Button("Allow\u{2026}") { Task { mayUseBluetooth = await BluetoothPermission.ask() } }
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        switch condition.kind {
        case .schedule(let days, let from, let to):
            VStack(alignment: .trailing, spacing: 6) {
                DayPicker(days: Binding { days } set: { condition.kind = .schedule(days: $0, from: from, to: to) })
                HStack {
                    yesOrNo
                    TimeField(minutes: Binding { from } set: { condition.kind = .schedule(days: days, from: $0, to: to) })
                    Text("to")
                    TimeField(minutes: Binding { to } set: { condition.kind = .schedule(days: days, from: from, to: $0) })
                }
            }
        case .battery(let bound, let percent):
            number(bound, percent, 5...100, step: 5, unit: "%") { .battery($0, percent: $1) }
        case .displays(let bound, let count):
            number(bound, count, 0...8, step: 1, unit: "") { .displays($0, $1) }
        case .idle(let bound, let minutes):
            number(bound, minutes, 1...240, step: 1, unit: " min") { .idle($0, minutes: $1) }
        case .cpu(let bound, let percent):
            number(bound, percent, 5...100, step: 5, unit: "%") { .cpu($0, percent: $1) }
        case .app(let id, let name):
            HStack { yesOrNo; AppChooser(id: id, name: name) { condition.kind = .app(id: $0, name: $1) } }
        case .appInFront(let id, let name):
            HStack { yesOrNo; AppChooser(id: id, name: name) { condition.kind = .appInFront(id: $0, name: $1) } }
        case .program(let name):
            HStack { yesOrNo; field("ffmpeg", name) { .program(name: $0) } }
        case .folder(let path, let minutes):
            VStack(alignment: .trailing, spacing: 6) {
                HStack { yesOrNo; PathChooser(path: path, isFolder: true) { condition.kind = .folder(path: $0, minutes: minutes) } }
                Stepper("in the last \(minutes) min", value: Binding { minutes } set: { condition.kind = .folder(path: path, minutes: $0) }, in: 1...240)
            }
        case .signal(let name, let minutes):
            VStack(alignment: .trailing, spacing: 6) {
                HStack { yesOrNo; field("build", name) { .signal(name: $0, minutes: minutes) } }
                Stepper(minutes == 0 ? "until told otherwise" : "for up to \(minutes) min", value: Binding { minutes } set: { condition.kind = .signal(name: name, minutes: $0) }, in: 0...240)
                Button("Copy the Command") { copyCommand(name) }.disabled(!condition.isComplete)
            }
        case .script(let path, let seconds):
            VStack(alignment: .trailing, spacing: 6) {
                HStack { yesOrNo; PathChooser(path: path, isFolder: false) { condition.kind = .script(path: $0, seconds: seconds) } }
                Stepper("run every \(seconds) s", value: Binding { seconds } set: { condition.kind = .script(path: path, seconds: $0) }, in: 10...3600, step: 10)
                Text("It has to print on or off.").font(.callout).foregroundStyle(.secondary)
            }
        case .usb(let device):
            HStack { yesOrNo; DeviceChooser(device: device, none: "Nothing is plugged in") { Devices.usb() } choose: { condition.kind = .usb($0) } }
        case .bluetooth(let device):
            HStack { yesOrNo; DeviceChooser(device: device, none: "Nothing is paired") { Devices.bluetooth()?.paired ?? [] } choose: { condition.kind = .bluetooth($0) } }
        case .audioOutput(let device):
            HStack { yesOrNo; DeviceChooser(device: device, none: "No sound outputs") { Devices.audioOutputs() } choose: { condition.kind = .audioOutput($0) } }
        case .drive(let device):
            HStack { yesOrNo; DeviceChooser(device: device, none: "No other drives") { Devices.drives() } choose: { condition.kind = .drive($0) } }
        case .wifi(let name):
            HStack {
                yesOrNo
                field("Home", name) { .wifi(name: $0) }
                Button("This One") { if let now = Network.wifi(), !now.isEmpty { condition.kind = .wifi(name: now) } }.disabled(!mayReadWiFi)
            }
        case .address(let text):
            VStack(alignment: .trailing, spacing: 6) {
                HStack { yesOrNo; field("192.168.1.", text) { .address($0) } }
                addressHint
            }
        case .nameServer(let text):
            VStack(alignment: .trailing, spacing: 6) {
                HStack { yesOrNo; field("1.1.1.1", text) { .nameServer($0) } }
                if !text.isEmpty, !condition.isComplete { addressHint }
            }
        case .traffic(let bound, let kilobytes):
            number(bound, kilobytes, 10...100_000, step: kilobytes < 1000 ? 10 : 500, unit: " KB/s") { .traffic($0, kilobytes: $1) }
        case .port(let port, let isLocal):
            HStack {
                yesOrNo
                Picker("Side", selection: Binding { isLocal } set: { condition.kind = .port(port, isLocal: $0) }) {
                    Text("to port").tag(false)
                    Text("on this Mac's port").tag(true)
                }
                .labelsHidden()
                .fixedSize()
                TextField("Port", value: Binding { port } set: { condition.kind = .port(min(max($0, 1), 65535), isLocal: isLocal) }, format: .number.grouping(.never))
                    .labelsHidden()
                    .frame(width: 64)
            }
        default:
            yesOrNo
        }
    }

    private var addressHint: some View {
        Text("A whole address, the start of one with the dot after it, or a range such as 10.0.0.0/8.").font(.callout).foregroundStyle(.secondary)
    }

    private func field(_ example: String, _ text: String, _ kind: @escaping (String) -> Condition.Kind) -> some View {
        TextField(condition.kind.title, text: Binding { text } set: { condition.kind = kind($0) }, prompt: Text(example))
            .labelsHidden()
            .frame(width: 150)
    }

    private func copyCommand(_ name: String) {
        var link = URLComponents(string: "agentisland://signal")!
        link.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "state", value: "on")]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("open -g '\(link.string!.replacing("'", with: "%27"))'", forType: .string)
    }

    private var yesOrNo: some View {
        Picker(condition.kind.title, selection: $condition.isNot) {
            Text(condition.kind.choices.yes).tag(false)
            Text(condition.kind.choices.no).tag(true)
        }
        .labelsHidden()
        .fixedSize()
    }

    private func number(_ bound: Condition.Bound, _ value: Int, _ range: ClosedRange<Int>, step: Int, unit: String,
                        _ kind: @escaping (Condition.Bound, Int) -> Condition.Kind) -> some View {
        HStack {
            Picker(condition.kind.title, selection: Binding { bound } set: { condition.kind = kind($0, value) }) {
                ForEach(Condition.Bound.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Stepper("\(value)\(unit)", value: Binding { value } set: { condition.kind = kind(bound, $0) }, in: range, step: step)
                .monospacedDigit()
        }
    }
}

private struct AppChooser: View {
    let id: String
    let name: String
    let choose: (String, String) -> Void

    var body: some View {
        Menu(id.isEmpty ? "Choose\u{2026}" : name) {
            ForEach(RunningApps.all) { app in Button(app.name) { choose(app.id, app.name) } }
            Divider()
            Button("Another App\u{2026}") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
                choose(id, url.deletingPathExtension().lastPathComponent)
            }
        }
        .fixedSize()
    }
}

/// The devices there are now. One that is away keeps its place, by name.
private struct DeviceChooser: View {
    let device: Device
    let none: String
    let all: () -> [Device]
    let choose: (Device) -> Void
    @State private var found: [Device] = []

    var body: some View {
        Menu(device.id.isEmpty ? "Choose\u{2026}" : device.name) {
            if found.isEmpty { Text(none) }
            ForEach(found) { device in Button(device.name) { choose(device) } }
            Divider()
            Button("Look Again") { found = all() }
        }
        .fixedSize()
        .onAppear { found = all() }
    }
}

struct PathChooser: View {
    let path: String
    let isFolder: Bool
    let choose: (String) -> Void

    var body: some View {
        Button(path.isEmpty ? "Choose\u{2026}" : (path as NSString).lastPathComponent) {
            let panel = NSOpenPanel()
            (panel.canChooseDirectories, panel.canChooseFiles) = (isFolder, !isFolder)
            if panel.runModal() == .OK, let url = panel.url { choose(url.path) }
        }
        .help(path)
    }
}

private struct DayPicker: View {
    @Binding var days: Set<Int>

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Condition.Kind.week, id: \.self) { day in
                Toggle(Calendar.current.shortWeekdaySymbols[day - 1], isOn: Binding { days.contains(day) } set: { isOn in
                    if isOn { days.insert(day) } else if days.count > 1 { days.remove(day) }
                })
                .toggleStyle(.button)
                .controlSize(.small)
            }
        }
    }
}

private struct TimeField: View {
    @Binding var minutes: Int

    var body: some View {
        DatePicker("Time", selection: Binding {
            Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        } set: {
            let time = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        }, displayedComponents: .hourAndMinute)
        .labelsHidden()
        .fixedSize()
    }
}
