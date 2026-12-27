import AppKit

/// Which edge of the screen the island sits at.
enum IslandEdge: String, Codable, CaseIterable, Identifiable {
    case top, left, right
    var id: Self { self }
    var title: String {
        switch self {
        case .top: "Top"
        case .left: "Left edge"
        case .right: "Right edge"
        }
    }
}

/// Where the user wants the island.
struct IslandDock: Codable, Equatable {
    var edge = IslandEdge.top
    /// How far down a side it sits, from 0 to 1. At the top it is always in the middle.
    var along = 0.5
    /// The display it was put on, or nil for whichever suits best. While that one is
    /// unplugged the island goes by the same rule, and it goes back once it is there again.
    var display: String?
}

/// A display, and what the island needs to know about it.
struct IslandScreen: Equatable {
    var id = ""
    var name = ""
    var frame: CGRect
    /// What the menu bar and the Dock leave free.
    var visibleFrame: CGRect
    /// Its notch, from the left edge of the screen.
    var notch: CGRect?
    /// The Mac's own display, rather than one that was plugged in.
    var isBuiltIn: Bool

    @MainActor
    init(_ screen: NSScreen) {
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        name = screen.localizedName
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        isBuiltIn = CGDisplayIsBuiltin(number) != 0
        // The number can be another one tomorrow. This stays.
        if let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() { id = CFUUIDCreateString(nil, uuid) as String }
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = CGRect(x: left.width, y: 0, width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
        }
    }

    init(id: String = "", frame: CGRect, visibleFrame: CGRect, notch: CGRect? = nil, isBuiltIn: Bool) {
        (self.id, self.frame, self.visibleFrame, self.notch, self.isBuiltIn) = (id, frame, visibleFrame, notch, isBuiltIn)
    }

    /// On the whole desktop, with y growing downward.
    var desktopFrame: CGRect { CGRect(x: frame.minX, y: -frame.maxY, width: frame.width, height: frame.height) }

    /// Every display, the one with the menu bar first. `NSScreen.main` is another matter: that is
    /// wherever the user is typing.
    @MainActor
    static var all: [IslandScreen] {
        let screens = NSScreen.screens.map(IslandScreen.init)
        return !screens.isEmpty ? screens
            : [IslandScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), isBuiltIn: true)]
    }

    /// The one the island was put on. Without it, the one with a notch, or else the main one.
    static func chosen(for dock: IslandDock, among screens: [IslandScreen]) -> IslandScreen {
        screens.first { !$0.id.isEmpty && $0.id == dock.display } ?? screens.first { $0.notch != nil } ?? screens[0]
    }
}
