import AppKit

/// A right-click on the menu bar icon, or a click with two fingers or with Control held.
/// SwiftUI opens the menu for those as well, so they are taken before it sees them.
@MainActor
final class IconClicks {
    private var monitor: Any?

    init(onClick: @escaping @MainActor () -> Void) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            let isTaken = MainActor.assumeIsolated {
                guard Self.isSwitch(event.type, event.modifierFlags), Self.hasIcon(event.window?.contentView) else { return false }
                onClick()
                return true
            }
            return isTaken ? nil : event
        }
    }

    static func isSwitch(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseDown || type == .leftMouseDown && flags.contains(.control)
    }

    /// The icon has a window of its own, up in the menu bar.
    static func hasIcon(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view is NSStatusBarButton || view.subviews.contains(where: hasIcon)
    }

    isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
