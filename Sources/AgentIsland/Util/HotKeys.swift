import AppKit
import Carbon.HIToolbox
import Observation

/// A key that works in every app.
struct HotKey: Codable, Equatable, Hashable, Sendable {
    var code: UInt32
    /// As Carbon has them.
    var modifiers: UInt32
    /// The key as the keyboard had it when it was chosen.
    var key: String

    init(code: UInt32, modifiers: UInt32, key: String) { (self.code, self.modifiers, self.key) = (code, modifiers, key) }

    /// Nil for a key somebody would type: it takes Command, Control, or Option, or a
    /// function key.
    init?(code: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
        let special = Self.names[Int(code)], isFunction = special?.hasPrefix("F") == true
        guard isFunction || !flags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        guard let key = special ?? characters?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !key.isEmpty else { return nil }
        let modifiers = Self.modifiers.reduce(0) { flags.contains($1.flag) ? $0 | $1.carbon : $0 }
        self.init(code: UInt32(code), modifiers: UInt32(modifiers), key: key)
    }

    func isSameKey(as other: HotKey?) -> Bool { code == other?.code && modifiers == other?.modifiers }

    /// `\u{2303}\u{2325}K`
    var words: String { Self.modifiers.filter { modifiers & UInt32($0.carbon) != 0 }.map(\.symbol).joined() + key }

    private static let modifiers: [(flag: NSEvent.ModifierFlags, carbon: Int, symbol: String)] = [
        (.control, controlKey, "\u{2303}"), (.option, optionKey, "\u{2325}"), (.shift, shiftKey, "\u{21E7}"), (.command, cmdKey, "\u{2318}"),
    ]
    private static let names: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_ForwardDelete: "Forward Delete",
        kVK_LeftArrow: "\u{2190}", kVK_RightArrow: "\u{2192}", kVK_UpArrow: "\u{2191}", kVK_DownArrow: "\u{2193}",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
}

/// The keys that work in every app, and what each does. macOS needs no permission for these.
@MainActor
final class HotKeys {
    enum Action: String, CaseIterable, Identifiable {
        case awake, triggers, window
        var id: Self { self }

        var title: String {
            switch self {
            case .awake: "Keep awake, or let it sleep"
            case .triggers: "Pause triggers, or let them carry on"
            case .window: "Open Agent Island"
            }
        }
    }

    private static let signature: OSType = 0x4167_4973 // AgIs
    private var registered: [Action: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private let onPress: (Action) -> Void

    init(onPress: @escaping (Action) -> Void) { self.onPress = onPress }

    /// Takes the place of whatever was set before. Returns the ones macOS would not have.
    @discardableResult
    func set(_ keys: [String: HotKey]) -> Set<Action> {
        registered.values.forEach { UnregisterEventHotKey($0) }
        registered = [:]
        if !keys.isEmpty { listen() }
        var refused: Set<Action> = []
        for (index, action) in Action.allCases.enumerated() {
            guard let key = keys[action.rawValue] else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(key.code, key.modifiers, EventHotKeyID(signature: Self.signature, id: UInt32(index)), GetApplicationEventTarget(),
                                             OptionBits(kEventHotKeyExclusive), &ref)
            if status == noErr, let ref { registered[action] = ref } else { refused.insert(action) }
        }
        return refused
    }

    private func listen() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                 MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == HotKeys.signature else { return OSStatus(eventNotHandledErr) }
            let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue(), index = Int(id.id)
            MainActor.assumeIsolated { if Action.allCases.indices.contains(index) { keys.onPress(Action.allCases[index]) } }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    isolated deinit {
        registered.values.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}

/// Takes the next keys pressed, for one action at a time.
@MainActor
@Observable
final class KeyRecorder {
    enum Answer: Equatable {
        /// Nil to have none.
        case chosen(HotKey?)
        case leftAlone
    }

    /// What the keys will be for.
    private(set) var action: HotKeys.Action?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var answer: (Answer) -> Void = { _ in }

    /// Takes over from any other that was waiting, which stays as it was.
    func start(_ action: HotKeys.Action, answer: @escaping (Answer) -> Void) {
        (self.action, self.answer) = (action, answer)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, flags = event.modifierFlags, characters = event.charactersIgnoringModifiers
            MainActor.assumeIsolated { self?.press(code, flags, characters) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        (monitor, action, answer) = (nil, nil, { _ in })
    }

    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String?) {
        let isPlain = flags.isDisjoint(with: [.command, .control, .option]), key = HotKey(code: code, flags: flags, characters: characters)
        let answer = self.answer
        if isPlain, code == kVK_Escape {
            stop()
            answer(.leftAlone)
        } else if isPlain, code == kVK_Delete || code == kVK_ForwardDelete {
            stop()
            answer(.chosen(nil))
        } else if let key {
            stop()
            answer(.chosen(key))
        } else {
            // One that would only be typing is not taken.
            NSSound.beep()
        }
    }
}
