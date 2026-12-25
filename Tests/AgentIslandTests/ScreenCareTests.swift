import Foundation
import Testing

@testable import AgentIsland

@Suite("Looking after the screen")
struct ScreenCareTests {
    @Test("Starts the screen saver once nobody has touched the Mac for long enough")
    func saver() {
        let want = ScreenCare.Want(saverAfter: 300, exceptions: ["com.apple.QuickTimePlayerX"])
        func wants(_ want: ScreenCare.Want = want, idle: TimeInterval = 300, inFront: String? = "com.apple.finder", isRunning: Bool = false) -> Bool {
            ScreenCare.wantsSaver(want, idle: idle, inFront: inFront, isRunning: isRunning)
        }
        #expect(wants() && wants(inFront: nil))
        #expect(!wants(idle: 299))
        #expect(!wants(inFront: "com.apple.QuickTimePlayerX"), "a film is on")
        #expect(!wants(isRunning: true))
        #expect(!wants(ScreenCare.Want(saverAfter: nil)))
        #expect(!wants(ScreenCare.Want(saverAfter: 300, isDark: true)), "nobody can see it")
    }

    @Test("The screen saver it starts is where macOS keeps it")
    func engine() {
        let bundle = Bundle(url: ScreenCare.engine)
        #expect(bundle?.bundleIdentifier == ScreenCare.saver)
    }
}
