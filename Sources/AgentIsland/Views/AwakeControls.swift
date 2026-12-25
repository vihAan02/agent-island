import SwiftUI

extension AwakePolicy.WhenNeeded {
    func label(wait: TimeInterval) -> String {
        switch self {
        case .wait: "Wait \(Int(wait / 60)) minutes, then sleep"
        case .stay: "Stay awake until I answer"
        case .sleep: "Sleep right away"
        }
    }
}

/// The cup on a card and in the list: keeps the Mac awake until that session finishes.
struct AwakeButton: View {
    let model: IslandModel
    let session: AgentSession

    var body: some View {
        let isOn = model.awake.isOn(session.id)
        Button { model.keepAwake(session, !isOn) } label: {
            Image(systemName: isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
        }
        .help(isOn ? "Keeping this Mac awake until this session finishes. Click to stop."
              : "Keep this Mac awake until this session finishes")
        .accessibilityLabel("Keep awake until finished")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The part of the menu about keeping the Mac awake.
struct AwakeMenu: View {
    let model: IslandModel
    let helper: PowerHelper

    var body: some View {
        @Bindable var settings = model.settings
        let awake = model.awake

        Text(awake.summary)
        Toggle("Keep This Mac Awake", isOn: Binding { !awake.sessions.isEmpty } set: { model.switchAwake($0) })
        if awake.verdict.isHolding, settings.awakeWithLidClosed, helper.state == .notInstalled {
            Button("Keep the Lid Open, or Set Up the Lid Helper\u{2026}") { MainWindowController.shared.show(.awake) }
        }
        // macOS turns down its own Sleep meanwhile.
        if awake.lid == .holding { Button("Put This Mac to Sleep") { awake.sleepNow() } }
        Menu("Choose How Long") {
            Section("Until It Finishes") {
                Toggle("Every Agent", isOn: Binding { awake.isOn("agents") } set: { model.keepAwakeForAll($0) })
                ForEach(model.awakeChoices) { choice in
                    Toggle(choice.title, isOn: Binding { choice.isOn } set: { model.keepAwake(choice.id, title: choice.title, $0) })
                }
            }
            Section("For a While") {
                ForEach([30, 60, 120, 300], id: \.self) { minutes in
                    Button(minutes < 60 ? "\(minutes) Minutes" : minutes == 60 ? "1 Hour" : "\(minutes / 60) Hours") {
                        model.keepAwake(.date(Date().addingTimeInterval(Double(minutes) * 60)))
                    }
                }
                Button("Until I Turn It Off") { model.keepAwake(.never) }
                Button("Until a Time\u{2026}") { MainWindowController.shared.show(.awake) }
            }
            Section("While Something Runs") {
                Menu("An App Is Open") {
                    ForEach(RunningApps.all) { app in Button(app.name) { model.keepAwake(.app(id: app.id, name: app.name)) } }
                }
                Button("A File Downloads\u{2026}") { AwakeDownload.choose(for: model) }
                Button("A Program Runs\u{2026}") { MainWindowController.shared.show(.awake) }
            }
            if case .date = awake.timer?.end {
                Divider()
                Button("Add 30 Minutes") { model.extendTimer(by: 1800) }
            }
        }
        if !awake.triggers.all.isEmpty {
            Toggle("Pause Triggers", isOn: Binding { awake.triggers.isPaused } set: { model.pauseTriggers($0) })
        }
        Picker("When Claude Needs You", selection: $settings.awakeWhenNeeded) {
            ForEach(AwakePolicy.WhenNeeded.allCases) { Text($0.label(wait: settings.awakeWait)) }
        }
        Toggle("Sleep Until a Usage Limit Resets", isOn: $settings.awakeSleepsAtLimit)
    }
}
