import SwiftUI

/// How long this Mac was kept awake, what for, and why it ended each time.
struct HistoryPane: View {
    let history: AwakeHistory
    @Bindable var settings: IslandSettings
    /// Brings the one that is going on up to date.
    let look: () -> Void
    @State private var period = Period.week
    @State private var isClearing = false

    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "Last 7 Days", all = "Everything"
        var id: Self { self }

        func start(from now: Date) -> Date? {
            let today = Calendar.current.startOfDay(for: now)
            return switch self {
            case .today: today
            case .week: Calendar.current.date(byAdding: .day, value: -6, to: today)
            case .all: nil
            }
        }
    }

    private static let shown = 100

    var body: some View {
        let total = AwakeHistory.total(of: history.spans, since: period.start(from: Date()))
        Form {
            Section {
                Picker("Show", selection: $period) { ForEach(Period.allCases) { Text($0.rawValue) } }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                LabeledContent("Kept awake for", value: Self.length(total.seconds))
                LabeledContent("Times", value: total.times.formatted())
            }

            if !total.causes.isEmpty {
                Section {
                    ForEach(total.causes.prefix(8)) { cause in
                        LabeledContent { Text(Self.length(cause.seconds)).monospacedDigit() } label: { Text(cause.id).lineLimit(1) }
                    }
                } header: {
                    Text("What for")
                } footer: {
                    Text("Two at the same time each count in full.")
                }
            }

            Section {
                if history.spans.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                ForEach(history.spans.suffix(Self.shown).reversed()) { SpanRow(span: $0) }
            } header: {
                Text("Each time")
            } footer: {
                if history.spans.count > Self.shown { Text("These are the last \(Self.shown) of \(history.spans.count). Copy has all of them.") }
            }

            Section {
                Toggle("Keep a history", isOn: $settings.awakeKeepsHistory)
                HStack {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AwakeHistory.text(of: history.spans), forType: .string)
                    }
                    Button("Clear\u{2026}", role: .destructive) { isClearing = true }
                }
                .disabled(history.spans.isEmpty)
            } footer: {
                Text("It stays on this Mac, with the last \(AwakeHistory.most.formatted()) times. Copy makes a table that a spreadsheet can read.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("History")
        .confirmationDialog("Clear the history?", isPresented: $isClearing) {
            Button("Clear", role: .destructive) { history.clear() }
        } message: {
            Text("This cannot be undone.")
        }
        .task {
            while !Task.isCancelled {
                look()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    static func length(_ seconds: Double) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds.rounded() < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(seconds.rounded()).formatted(.units(allowed: units, width: .abbreviated))
    }
}

private struct SpanRow: View {
    let span: AwakeSpan

    var body: some View {
        LabeledContent {
            Text(HistoryPane.length(span.seconds)).monospacedDigit()
        } label: {
            Text(span.names.joined(separator: ", ")).lineLimit(1)
            Text("\((span.startedAt..<max(span.startedAt, span.endedAt)).formatted(date: .abbreviated, time: .shortened)) \u{00B7} \(span.ending ?? "Still going")")
        }
    }
}
