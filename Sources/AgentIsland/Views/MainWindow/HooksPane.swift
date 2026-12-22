import AppKit
import SwiftUI

/// Whether each agent's hooks are in place, and the buttons to change that.
struct HooksPane: View {
    let hooks: HookManager

    var body: some View {
        Form {
            HookSection(
                kind: .claude,
                title: "Claude Code",
                summary: "Reports prompts, questions, permission prompts, plans, errors, and the end of each turn. Without hooks a permission prompt looks just like a long-running tool.",
                hooks: hooks
            )
            HookSection(
                kind: .codex,
                title: "Codex",
                summary: "Optional: Codex's session files already report most of this. Add hooks if approval requests never turn a circle amber. Codex may ask you to trust them the first time.",
                hooks: hooks
            )
            Section {
                Text("Every hook but two runs in the background, prints nothing, and gives up after 300 ms, so it never slows an agent down. The other two wait only for an answer from a card. Each settings file is backed up to `.agent-island.bak` before it changes. If you move the app, repair the hooks so they point at the new copy.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Hooks")
        .onAppear { hooks.refresh() }
    }
}

private struct HookSection: View {
    let kind: AgentKind
    let title: String
    let summary: String
    let hooks: HookManager

    var body: some View {
        let state = hooks.state(for: kind), path = HookManager.settingsPath(for: kind)
        let (status, symbol, color): (String, String, Color) = switch state {
        case .notInstalled: ("Not installed", "circle.dashed", .secondary)
        case .installed: ("Installed", "checkmark.circle.fill", IslandStyle.complete)
        case .elsewhere: ("Installed for another copy of the app", "exclamationmark.triangle.fill", IslandStyle.question)
        }

        Section {
            LabeledContent("Status") { Label(status, systemImage: symbol).foregroundStyle(color) }

            if case .elsewhere(let commands) = state {
                Text("They run \(commands.map(Self.short).joined(separator: ", ")), not this copy of the app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let error = hooks.errors[kind] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(IslandStyle.error)
                    .textSelection(.enabled)
            }

            HStack {
                if state != .installed {
                    Button(state == .notInstalled ? "Add Hooks" : "Repair") { hooks.install(kind) }.buttonStyle(.borderedProminent)
                }
                if state != .notInstalled { Button("Remove Hooks") { hooks.uninstall(kind) } }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                    .disabled(!FileManager.default.fileExists(atPath: path))
            }
        } header: {
            Text(title)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary)
                Text(Self.short(path)).monospaced()
            }
        }
    }

    private static func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}
