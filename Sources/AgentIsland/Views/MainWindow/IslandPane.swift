import SwiftUI

/// What the island watches, how the circles behave, and which Codex pet to show.
struct IslandPane: View {
    @Bindable var settings: IslandSettings
    /// Whether macOS lets the app paste into Claude. Read when the page shows and each
    /// time the app comes back from System Settings.
    @State private var isAllowed = ChatPaster.isAllowed
    @State private var screens = IslandScreen.all

    var body: some View {
        let isAtTop = settings.dock.edge == .top, island = isAtTop ? "notch" : "island"
        Form {
            Section {
                Picker("Sits at", selection: $settings.dock.edge) {
                    ForEach(IslandEdge.allCases) { Text($0.title) }
                }
                .pickerStyle(.segmented)

                if screens.count > 1 {
                    Picker("Display", selection: $settings.dock.display) {
                        Text("Automatic").tag(String?.none)
                        ForEach(screens, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                    }
                }
            } header: {
                Text("Position")
            } footer: {
                Text("Or drag the island itself to another edge, or to another display. On this Mac's own display, the top is the notch. On any other display the island floats just clear of the edge. At a side it stands on end, a little wider than a circle, and shows your usage as three rings.")
            }

            Section {
                Toggle(isOn: $settings.watchClaude) {
                    Text("Claude Code")
                    Text("The Code tab in Claude.app, and the claude CLI")
                }
                Toggle(isOn: $settings.watchCodex) {
                    Text("Codex")
                    Text("Codex in ChatGPT.app, and the codex CLI")
                }
            } header: {
                Text("Watch")
            } footer: {
                Text("Switching an agent off sends its circles back into the \(island) straight away.")
            }

            Section {
                Picker("Circles", selection: $settings.visibility) {
                    ForEach(IslandSettings.Visibility.allCases) { Text($0.label) }
                }
                .pickerStyle(.radioGroup)

                Picker("New circles appear", selection: $settings.newCircleSide) {
                    Text(isAtTop ? "Left of the notch" : "Above the island").tag(IslandSide.left)
                    Text(isAtTop ? "Right of the notch" : "Below the island").tag(IslandSide.right)
                }
                .pickerStyle(.segmented)

                if settings.visibility == .popThenTuck {
                    LabeledContent("Tuck back after") {
                        Slider(value: $settings.tuckAfter, in: 2...30, step: 1).frame(maxWidth: 220)
                        Text("\(Int(settings.tuckAfter)) s").monospacedDigit().frame(width: 34, alignment: .trailing)
                    }
                }
            } header: {
                Text("Circles")
            } footer: {
                Text(settings.visibility == .stayWhileWorking
                     ? "A circle stays beside the \(island) for as long as its agent works, and for ten minutes after it finishes. Drag a circle to move it to the other side of the \(island), or to reorder it."
                     : "A circle pops out with news, then slides back into the \(island). Questions, plans, and errors stay out until they are handled. Point at the \(island) to bring every circle back out. Drag a circle to move it to the other side.")
            }

            Section {
                Picker("Show as", selection: $settings.meterStyle) {
                    ForEach(MeterStyle.allCases) { Text($0.label) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Usage Meters")
            } footer: {
                Text(!isAtTop ? "At a side of the screen, the island always shows three small rings: 5 hours, 1 week, and context. Click one to open it into bars with more detail."
                     : settings.meterStyle == .rings
                     ? "While a card is open, the notch shows three small rings: 5 hours, 1 week, and context. Click one to unroll it into a bar with more detail."
                     : "While a card is open, the notch shows three bars with their figures: 5 hours, 1 week, and context. Click one for more detail.")
            }

            Section {
                Picker("Return on a card", selection: $settings.pasteSends) {
                    Text("Pastes and sends").tag(true)
                    Text("Only pastes").tag(false)
                }
                .pickerStyle(.segmented)

                LabeledContent("Accessibility") {
                    if isAllowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(IslandStyle.complete)
                    } else {
                        Button("Allow\u{2026}", action: ChatPaster.requestPermission)
                    }
                }
            } header: {
                Text("Messages")
            } footer: {
                Text("A message typed on a card goes into that chat's own box in the Claude app, as if you had typed it there. Pasting takes Accessibility permission; without it, the chat opens and the message waits on your clipboard.")
            }

            Section("Codex Pet") { PetPicker(selection: $settings.codexPetID) }
        }
        .formStyle(.grouped)
        .navigationTitle("Island")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAllowed = ChatPaster.isAllowed
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in screens = IslandScreen.all }
    }
}

/// A grid of the pets the Codex app ships, plus any you hatched yourself.
private struct PetPicker: View {
    @Binding var selection: String
    private let store = PetStore.shared

    var body: some View {
        Group {
            if store.ids.isEmpty {
                Text("Install ChatGPT.app to use the Codex pets. Until then Codex circles show a plain stand-in.")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 120), spacing: 12)], spacing: 12) {
                    ForEach(store.ids, id: \.self, content: tile)
                }
                .padding(.vertical, 4)
            }
        }
        .task { await store.loadIDs() }
    }

    private func tile(_ pet: String) -> some View {
        let isSelected = pet == selection, name = PetStore.name(for: pet)
        return Button { selection = pet } label: {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.16) : .primary.opacity(0.05))
                    switch store.previews[pet] {
                    case .some(let image?): Image(decorative: image, scale: 2).resizable().scaledToFit().padding(6)
                    case .some(nil): Image(systemName: "questionmark").foregroundStyle(.secondary)
                    case nil: ProgressView().controlSize(.small)
                    }
                }
                .frame(height: 80)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                }
                Text(name)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task { await store.loadPreview(pet) }
    }
}
