import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Keeps the Mac awake for something other than an agent: a while, until a time of day, or
/// for as long as an app, a program, or a download takes.
struct AwakeTimerSection: View {
    enum Kind: CaseIterable, Identifiable {
        case duration, clock, app, process, download, forever
        var id: Self { self }

        var label: String {
            switch self {
            case .duration: "For a while"
            case .clock: "Until a time"
            case .app: "While an app is open"
            case .process: "While a program runs"
            case .download: "While a file downloads"
            case .forever: "Until I turn it off"
            }
        }
    }

    let model: IslandModel
    @Bindable var settings: IslandSettings

    @State private var kind = Kind.duration
    @State private var minutes = 60.0
    @State private var clock = Date().addingTimeInterval(3600)
    @State private var appID = ""
    @State private var process = ""

    var body: some View {
        Section {
            if let timer = model.awake.timer {
                LabeledContent(timer.end.words.capitalizedFirst) {
                    if case .date = timer.end { Button("Add 30 Minutes") { model.extendTimer(by: 1800) } }
                    Button("Stop") { model.keepAwake("timer", title: "", false) }
                }
            }
            Picker("Keep awake", selection: $kind) {
                ForEach(Kind.allCases) { Text($0.label) }
            }
            choice
            if kind != .download {
                Button(model.awake.timer == nil ? "Start" : "Start Instead") { end.map { model.keepAwake($0) } }
                    .disabled(end == nil)
            }
            Picker("When Agent Island opens", selection: $settings.awakeAtLaunch) {
                ForEach(LaunchTimer.allCases) { Text($0.label) }
            }
            Toggle("Show the time left in the menu bar", isOn: $settings.awakeShowsTime)
            Toggle("Stop when I put this Mac to sleep", isOn: $settings.awakeEndsOnSleep)
            Toggle("Stop when I switch to another user", isOn: $settings.awakeEndsOnUserSwitch)
        } header: {
            Text("Keep awake for something else")
        } footer: {
            Text("One of these runs at a time, next to any sessions switched on above. Stopping it leaves those alone.")
        }
    }

    @ViewBuilder private var choice: some View {
        switch kind {
        case .duration:
            LabeledContent("Length") {
                Slider(value: $minutes, in: 15...720, step: 15).frame(maxWidth: 220)
                Text(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
                    .monospacedDigit().frame(width: 64, alignment: .trailing)
            }
        case .clock:
            DatePicker("Time", selection: $clock, displayedComponents: .hourAndMinute)
        case .app:
            Picker("App", selection: $appID) {
                Text("Choose\u{2026}").tag("")
                ForEach(RunningApps.all) { Text($0.name).tag($0.id) }
            }
        case .process:
            TextField("Program", text: $process, prompt: Text("ffmpeg, as Activity Monitor names it"))
        case .download:
            Button("Choose the File\u{2026}") { AwakeDownload.choose(for: model) }
        case .forever:
            EmptyView()
        }
    }

    /// What Start would start, or nil while something is still to be chosen.
    private var end: AwakeSession.End? {
        switch kind {
        case .duration: .date(Date().addingTimeInterval(minutes * 60))
        case .clock: AwakeEnds.next(clock, after: Date()).map { .date($0) }
        case .app: RunningApps.all.first { $0.id == appID }.map { .app(id: $0.id, name: $0.name) }
        case .process:
            process.trimmingCharacters(in: .whitespaces).isEmpty ? nil : .process(name: process.trimmingCharacters(in: .whitespaces))
        case .download: nil
        case .forever: .never
        }
    }
}

/// The apps with a window or a Dock icon, by name.
@MainActor
enum RunningApps {
    struct App: Identifiable, Equatable {
        var id: String
        var name: String
    }

    #if DEBUG
    /// Stands in for the real list in pictures.
    static var sample: [App]?
    #endif

    static var all: [App] {
        #if DEBUG
        if let sample { return sample }
        #endif
        let own = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> App? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, id != own, let name = app.localizedName else { return nil }
            return App(id: id, name: name)
        }
        // An app open twice is still one app to wait for.
        return Dictionary(apps.map { ($0.id, $0) }) { first, _ in first }.values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

@MainActor
enum AwakeDownload {
    /// Asks for the file. A panel is also what lets the app look in the Downloads folder.
    static func choose(for model: IslandModel) {
        let panel = NSOpenPanel()
        panel.message = "Choose the file that is downloading. This Mac may sleep once it has arrived."
        panel.prompt = "Keep Awake"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        // Safari's unfinished downloads are packages.
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.keepAwake(.download(path: url.path))
    }
}

extension LaunchTimer {
    var label: String {
        switch self {
        case .off: "Do nothing"
        case .agents: "Keep awake until every agent finishes"
        case .halfHour: "Keep awake for 30 minutes"
        case .hour: "Keep awake for 1 hour"
        case .twoHours: "Keep awake for 2 hours"
        case .fiveHours: "Keep awake for 5 hours"
        case .forever: "Keep awake until I turn it off"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
