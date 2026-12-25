import AppKit

/// The transparent overlay that sits over the menu bar, level with the notch.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // Above the menu bar, so the circles can sit in the menu bar strip.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        // Clicks land on the circles only; PanelController flips this as the pointer moves.
        ignoresMouseEvents = true
        // Buttons work without taking focus. Only the card's message field makes the
        // panel key, so typing there never activates the app or pulls a window forward.
        becomesKeyOnlyIfNeeded = true
        setAccessibilityLabel("Agent Island")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Keeps the panel glued to the notch, and decides when it should take clicks.
@MainActor
final class PanelController {
    private let model: IslandModel
    private let panel = NotchPanel()
    private let view: IslandView
    private var monitors: [Any] = []

    init(model: IslandModel) {
        self.model = model
        view = IslandView(model: model)
        view.onNews = { [weak self] in self?.follow() }
        view.onPointer = { [weak self] in self?.pointerMoved() }
        panel.contentView = view
        follow()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                model.placeIsland()
                // Now, since nothing is drawn while the panel is on a screen that has gone. And
                // the system may have moved the panel though the notch is where it was.
                self?.follow()
            }
        }
    }

    /// Fits the panel to what the island shows. It is only the strip the circles are in
    /// until something opens: a small window is cheaper to keep on screen.
    private func follow() {
        let wanted = model.isAnythingOut ? model.geometry.panelFrame : model.geometry.compactFrame
        if panel.frame != wanted {
            // The card's field is gone; typing goes back to wherever it was.
            if model.cardID == nil { panel.makeFirstResponder(nil) }
            panel.setFrame(wanted, display: false)
        }
        // A pill can be picked up with no circle there.
        listen(!model.bubbles.isEmpty || model.geometry.form == .pill)
        // A circle may have slid out from under a pointer that is holding still.
        pointerMoved()
    }

    /// Watches the pointer for as long as there is something for it to meet. These
    /// only see events bound for other apps; the view reports the ones that are ours.
    private func listen(_ on: Bool) {
        guard on == monitors.isEmpty else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = !on ? [] : [
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            },
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.expand(nil) }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { if let self, event.window !== self.panel { self.model.expand(nil) } }
                return event
            },
        ].compactMap(\.self)
    }

    private func pointerMoved() {
        let whole = model.geometry.panelFrame, pointer = NSEvent.mouseLocation
        let point = CGPoint(x: pointer.x - whole.minX, y: whole.maxY - pointer.y)
        // A little slack around the strip, for a pointer on its way to the card.
        let slack = model.geometry.turned(CGPoint(x: -4, y: -12))
        let isNear = panel.frame.insetBy(dx: slack.x, dy: slack.y).contains(pointer)
        model.setPointer(isNear ? point : nil)
        // The menu bar gets every click that is not on a circle or the card.
        let isOurs = isNear && model.takesClicks(at: point) || model.press != nil || model.grab != nil
        if panel.ignoresMouseEvents == isOurs { panel.ignoresMouseEvents = !isOurs }
    }
}
