import SwiftUI

/// The main window: a sidebar of pages, and the page on the right.
struct MainWindowView: View {
    @Bindable var state: MainWindowState
    let model: IslandModel
    let hooks: HookManager
    let powerHelper: PowerHelper

    var body: some View {
        NavigationSplitView {
            List(selection: $state.section) {
                ForEach(MainSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol)
                        .badge(section == .agents ? model.sessions.count : 0)
                        .tag(section)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            switch state.section ?? .agents {
            case .agents: AgentsPane(model: model, hooks: hooks) { state.section = .hooks }
            case .island: IslandPane(settings: model.settings)
            case .awake: AwakePane(model: model, settings: model.settings, helper: powerHelper)
            case .triggers: TriggersPane(model: model)
            case .history: HistoryPane(history: model.awake.history, settings: model.settings) { model.rebuild() }
            case .hooks: HooksPane(hooks: hooks)
            case .general: GeneralPane(settings: model.settings, hotKeys: AppEnvironment.shared.hotKeys)
            }
        }
    }
}

/// Every live session, with what it is doing and a way to jump to it.
struct AgentsPane: View {
    let model: IslandModel
    let hooks: HookManager
    let showHooks: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if model.settings.watchClaude, hooks.state(for: .claude) != .installed { hooksBanner }

            if model.sessions.isEmpty {
                ContentUnavailableView(
                    "No Agents Running", systemImage: "circle.dashed",
                    description: Text("Start a Claude Code session or a Codex thread. On its first prompt it shows up here, and as a circle beside the notch.")
                )
            } else {
                List(model.sessions) { AgentRow(model: model, session: $0) }
                    .listStyle(.inset)
                    // A row that arrives while the window is open would otherwise keep
                    // the list's default height, and be cut off.
                    .environment(\.defaultMinListRowHeight, 68)
            }
        }
        .navigationTitle("Agents")
        .navigationSubtitle(model.summary)
    }

    /// Nudges toward the hooks when Claude sessions are being watched without them.
    private var hooksBanner: some View {
        let isMissing = hooks.state(for: .claude) == .notInstalled
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.title3)
                .foregroundStyle(IslandStyle.question)
            VStack(alignment: .leading, spacing: 1) {
                Text(isMissing ? "Claude hooks are off" : "Claude hooks point at another copy of the app")
                    .font(.callout.weight(.semibold))
                Text(isMissing ? "Without them a permission prompt looks just like a long-running tool."
                     : "The app moved since they were added, so Claude sessions report nothing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(isMissing ? "Set Up\u{2026}" : "Repair\u{2026}", action: showHooks)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding([.horizontal, .top], 12)
    }
}

/// One session: its circle, what it is up to, and how long for.
private struct AgentRow: View {
    let model: IslandModel
    let session: AgentSession

    var body: some View {
        let accent = IslandStyle.ring(for: session)

        HStack(spacing: 12) {
            CircleBadge(session: session, pet: model.settings.codexPetID)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle).font(.headline)
                Text(location).foregroundStyle(.secondary)
                Text(session.statusLine).foregroundStyle(accent)
            }
            .font(.subheadline)
            .lineLimit(1)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                Text(session.effortLabel)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.15), in: Capsule())
                ElapsedText(session: session).font(.caption).foregroundStyle(.secondary)
            }

            AwakeButton(model: model, session: session)
                .buttonStyle(.borderless)
                .foregroundStyle(model.awake.isOn(session.id) ? accent : .secondary)
            Button("Open") { model.open(id: session.id) }
                .help("Open this chat")
            Button { model.dismiss(id: session.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Hide this circle until you next send the agent a message")
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(id: session.id) }
    }

    /// Repo, branch, and where the chat runs, whichever are known.
    private var location: String {
        let parts = [session.repo, session.branch, session.hostLabel].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? session.kind.name : parts.joined(separator: " \u{00b7} ")
    }
}
