import Foundation
import Testing

@testable import agent_island_power

/// The rules for when the Mac's sleep goes off and comes back on.
@Suite("Power helper")
struct PowerHelperTests {
    /// Runs a keeper against a pretend Mac, a second at a time.
    private struct Mac {
        var keeper: Keeper
        var state = PowerState()
        var uptime: TimeInterval = 1000
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        var log: [Keeper.Effect] = []
        /// Commands that change nothing, as when macOS refuses.
        var isStuck = false

        init(_ state: PowerState = PowerState(), ownsSwitch: Bool = false) {
            self.state = state
            keeper = Keeper(ownsSwitch: ownsSwitch)
        }

        var now: Moment { Moment(date: date, uptime: uptime) }

        mutating func tick() {
            for effect in keeper.tick(state, at: now) {
                log.append(effect)
                guard !isStuck else { continue }
                switch effect {
                case .disableSleep: state.sleepDisabled = true
                case .enableSleep:
                    state.sleepDisabled = false
                    keeper.restored()
                case .sleepNow, .wakeFully: break
                }
            }
        }

        /// `client` keeps saying it is there.
        mutating func run(_ seconds: Int, client: Int? = nil) {
            for _ in 0..<seconds {
                uptime += 1
                date += 1
                if let client { keeper.heard(from: client, at: now) }
                tick()
            }
        }

        mutating func sleep(_ seconds: TimeInterval) { date += seconds }
        mutating func hold(_ client: Int = 1, docked: Bool = false) { keeper.hold(client, docked: docked, at: now); tick() }
        mutating func release(_ client: Int = 1) { keeper.release(client); tick() }
    }

    private let closedOnBattery = PowerState(lidClosed: true, onBattery: true)

    @Test func holdsAndLetsGo() {
        var mac = Mac()
        mac.hold()
        mac.run(600, client: 1)
        #expect(mac.log == [.disableSleep])
        mac.release()
        mac.run(120)
        #expect(mac.log == [.disableSleep, .enableSleep])
        #expect(mac.keeper.isIdle)
    }

    @Test func aQuietClientLosesItsHold() {
        var mac = Mac()
        mac.hold()
        mac.run(14)
        #expect(mac.state.sleepDisabled)
        mac.run(5)
        #expect(!mac.state.sleepDisabled)
    }

    @Test func timeAsleepIsNotSilence() {
        var mac = Mac()
        mac.hold()
        mac.sleep(3600)
        mac.run(2)
        #expect(mac.state.sleepDisabled)
    }

    @Test func theLastClientLetsGo() {
        var mac = Mac()
        mac.hold(1)
        mac.hold(2)
        mac.release(1)
        #expect(mac.state.sleepDisabled)
        mac.release(2)
        #expect(!mac.state.sleepDisabled)
    }

    @Test func putsTheSwitchBackOnIfSomethingResetsIt() {
        var mac = Mac()
        mac.hold()
        mac.state.sleepDisabled = false
        mac.run(1, client: 1)
        #expect(mac.log == [.disableSleep, .disableSleep])
    }

    @Test func leavesSomeoneElsesSwitchAlone() {
        var mac = Mac(PowerState(lidClosed: true, onBattery: true, sleepDisabled: true))
        mac.hold()
        mac.run(30, client: 1)
        mac.release()
        mac.run(120)
        #expect(mac.log.isEmpty)
        #expect(mac.state.sleepDisabled)
    }

    @Test func takesOverWhenSomeoneElseLetsGo() {
        var mac = Mac(PowerState(sleepDisabled: true))
        mac.hold()
        mac.state.sleepDisabled = false
        mac.run(1, client: 1)
        #expect(mac.log == [.disableSleep])
        mac.release()
        #expect(!mac.state.sleepDisabled)
    }

    @Test func cleansUpAfterACrash() {
        var mac = Mac(PowerState(sleepDisabled: true), ownsSwitch: true)
        mac.run(2)
        #expect(mac.log == [.enableSleep])
        #expect(!mac.keeper.ownsSwitch)
    }

    /// Just after a restart, macOS can say that sleep is on before it has read that it is off.
    @Test func cleansUpAfterACrashWhateverMacOSSaysAtFirst() {
        var mac = Mac(PowerState(sleepDisabled: false), ownsSwitch: true)
        mac.isStuck = true
        mac.run(3)
        #expect(mac.log == [.enableSleep, .enableSleep, .enableSleep] && mac.keeper.ownsSwitch)
        mac.state.sleepDisabled = true
        mac.isStuck = false
        mac.run(2)
        #expect(!mac.state.sleepDisabled && !mac.keeper.ownsSwitch)
        #expect(mac.log.count == 4)
    }

    /// A change that macOS shows late, with the hold let go in between.
    @Test func undoesAChangeThatHasNotShownYet() {
        var mac = Mac()
        mac.isStuck = true
        mac.hold()
        mac.isStuck = false
        mac.release()
        #expect(mac.log == [.disableSleep, .enableSleep])
        mac.run(2)
        #expect(!mac.keeper.ownsSwitch && mac.log.count == 2)
    }

    @Test func keepsTryingToSwitchSleepBackOn() {
        var mac = Mac()
        mac.hold()
        mac.isStuck = true
        mac.release()
        mac.run(3)
        #expect(mac.log.count { $0 == .enableSleep } == 4)
        #expect(mac.keeper.ownsSwitch)
        mac.isStuck = false
        mac.run(2)
        #expect(!mac.keeper.ownsSwitch)
    }

    // MARK: Lid

    @Test func sleepsAClosedMacAfterTheHold() {
        var mac = Mac(closedOnBattery)
        mac.hold()
        mac.release()
        mac.run(19)
        #expect(!mac.log.contains(.sleepNow))
        mac.run(1)
        #expect(mac.log == [.disableSleep, .enableSleep, .sleepNow])
    }

    @Test func sleepsAClosedMacAfterACrash() {
        var mac = Mac(PowerState(lidClosed: true, onBattery: true, sleepDisabled: true), ownsSwitch: true)
        mac.run(25)
        #expect(mac.log == [.enableSleep, .sleepNow])
    }

    @Test func openingTheLidCallsOffTheSleep() {
        var mac = Mac(closedOnBattery)
        mac.hold()
        mac.release()
        mac.run(10)
        mac.state.lidClosed = false
        mac.run(1)
        mac.state.lidClosed = true
        mac.run(60)
        #expect(!mac.log.contains(.sleepNow))
    }

    @Test func aNewHoldCallsOffTheSleep() {
        var mac = Mac(closedOnBattery)
        mac.hold()
        mac.release()
        mac.run(10)
        mac.hold()
        mac.run(60, client: 1)
        #expect(!mac.log.contains(.sleepNow))
    }

    @Test(arguments: [(true, true, true), (true, false, true), (false, false, true), (false, true, false)])
    func sleepsOnlyWhenMacOSWould(onBattery: Bool, display: Bool, sleeps: Bool) {
        var mac = Mac(PowerState(lidClosed: true, onBattery: onBattery, hasExternalDisplay: display))
        mac.hold()
        mac.release()
        mac.run(25)
        #expect(mac.log.contains(.sleepNow) == sleeps)
    }

    /// A DisplayLink display, say, that only the app can see.
    @Test func goesByTheAppsWordOnADisplay() {
        for (docked, onBattery, sleeps) in [(true, false, false), (true, true, true), (false, false, true)] {
            var mac = Mac(PowerState(lidClosed: true, onBattery: onBattery))
            mac.hold(docked: docked)
            mac.release()
            mac.run(25)
            #expect(mac.log.contains(.sleepNow) == sleeps)
        }
        // Its last word counts, not its first.
        var mac = Mac(PowerState(lidClosed: true))
        mac.hold(docked: true)
        mac.hold()
        mac.release()
        mac.run(25)
        #expect(mac.log.contains(.sleepNow))
        #expect(Request(line: "hold docked") == .hold(docked: true) && Request(line: "hold undocked") == nil && Request(line: "hold docked 1") == nil)
    }

    @Test func triesToSleepThreeTimesAtMost() {
        var mac = Mac(closedOnBattery)
        mac.hold()
        mac.release()
        mac.run(600)
        #expect(mac.log.count { $0 == .sleepNow } == 3)
    }

    @Test func onceAsleepItIsLeftToWake() {
        var mac = Mac(closedOnBattery)
        mac.hold()
        mac.release()
        mac.run(21)
        mac.sleep(900)
        mac.run(300)
        #expect(mac.log.count { $0 == .sleepNow } == 1)
    }

    // MARK: Scheduled wake

    @Test func aWakeHoldsUntilTheAppTakesOver() {
        var mac = Mac(closedOnBattery)
        mac.keeper.setWake(mac.date + 3600)
        mac.tick()
        #expect(!mac.keeper.isActive && !mac.keeper.isIdle)
        mac.sleep(3600)
        mac.run(1)
        #expect(mac.log == [.wakeFully, .disableSleep])
        mac.hold()
        mac.run(600, client: 1)
        #expect(mac.state.sleepDisabled)
        mac.release()
        #expect(!mac.state.sleepDisabled)
    }

    @Test func aWakeNobodyTakesUpGoesBackToSleep() {
        var mac = Mac(closedOnBattery)
        mac.keeper.setWake(mac.date + 3600)
        mac.tick()
        mac.sleep(3600)
        mac.run(299)
        #expect(mac.state.sleepDisabled)
        mac.run(30)
        #expect(mac.log == [.wakeFully, .disableSleep, .enableSleep, .sleepNow])
    }

    @Test func aWakeLongGoneIsIgnored() {
        var mac = Mac(closedOnBattery)
        mac.keeper.setWake(mac.date + 60)
        mac.sleep(7200)
        mac.run(5)
        #expect(mac.log.isEmpty)
        #expect(mac.keeper.isIdle)
    }

    @Test func cancellingAWakeDropsItsHold() {
        var mac = Mac()
        mac.keeper.setWake(mac.date + 10)
        mac.run(12)
        #expect(mac.state.sleepDisabled)
        mac.keeper.setWake(nil)
        mac.run(2)
        #expect(!mac.state.sleepDisabled)
    }

    @Test func wakesOnlyWithinADay() {
        let now = Mac().now
        #expect(Keeper.refusal(forWakeAt: now.date + 5, now: now) != nil)
        #expect(Keeper.refusal(forWakeAt: now.date - 60, now: now) != nil)
        #expect(Keeper.refusal(forWakeAt: now.date + 26 * 3600, now: now) != nil)
        #expect(Keeper.refusal(forWakeAt: now.date + 5 * 3600, now: now) == nil)
    }

    // MARK: Requests

    @Test func readsOnlyTheRequestsItKnows() {
        #expect(Request(line: "hold") == .hold(docked: false))
        #expect(Request(line: "wake 1800000000") == .wake(at: Date(timeIntervalSince1970: 1_800_000_000)))
        for line in ["", "hold 5", "wake", "wake soon", "wake -5", "wake 1e9", "wake 1800000000 now", "wake 999999999999", "HOLD", "sleepnow", "hold;ls"] {
            #expect(Request(line: line) == nil, "\(line)")
        }
    }
}
