import Foundation
import Testing

@testable import AgentIsland

@Suite("Pop, then tuck back")
struct MotionTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let retract: TimeInterval = 0.55

    private func session(_ status: AgentStatus, changedSecondsAgo age: TimeInterval, retiring: Bool = false) -> AgentSession {
        var session = AgentSession(id: "claude:s1", kind: .claude, now: start.addingTimeInterval(-age))
        session.status = status
        session.statusChangedAt = start.addingTimeInterval(-age)
        session.isRetiring = retiring
        return session
    }

    @Test("Circles never tuck while tucking is off")
    func stayModeNeverTucks() {
        let old = session(.working, changedSecondsAgo: 3600)
        #expect(!CircleMotion.shouldTuck(old, tuckAfter: nil, isPeeking: false, now: start))
    }

    @Test("Old news tucks away; fresh news and questions stay out")
    func tuckRules() {
        #expect(CircleMotion.shouldTuck(session(.working, changedSecondsAgo: 6), tuckAfter: 5, isPeeking: false, now: start))
        #expect(CircleMotion.shouldTuck(session(.complete, changedSecondsAgo: 6), tuckAfter: 5, isPeeking: false, now: start))
        #expect(!CircleMotion.shouldTuck(session(.working, changedSecondsAgo: 2), tuckAfter: 5, isPeeking: false, now: start))

        for status in [AgentStatus.question, .plan, .error] {
            #expect(
                !CircleMotion.shouldTuck(session(status, changedSecondsAgo: 60), tuckAfter: 5, isPeeking: false, now: start),
                "\(status) still wants an answer"
            )
        }
    }

    @Test("Peeking holds every circle out")
    func peekHoldsOut() {
        let old = session(.working, changedSecondsAgo: 60)
        #expect(!CircleMotion.shouldTuck(old, tuckAfter: 5, isPeeking: true, now: start))
    }

    // MARK: - Moving

    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    /// The biggest step any part of the motion takes from one 120th of a second to the next.
    private func biggestStep(of value: (Date) -> Double, from: Double, to: Double) -> Double {
        let values = stride(from: from, through: to, by: 1.0 / 120).map { value(at($0)) }
        return zip(values, values.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    @Test("A tucked circle slides in, then sits still")
    func tuckSettles() {
        var motion = CircleMotion(at: CGPoint(x: 40, y: 16), now: start)
        #expect(motion.isHidden(at: start), "a circle first seen with old news never flashes")
        motion.setOut(true, at: start)
        #expect(motion.isOut && !motion.isHidden(at: start))

        motion.setOut(false, at: at(6))
        #expect(!motion.isHidden(at: at(6.3)), "still sliding in")
        #expect(motion.isHidden(at: at(7)))
        #expect(!motion.isMoving(at: at(7)))

        // Staying tucked does not restart the slide.
        motion.setOut(false, at: at(30))
        #expect(motion.isHidden(at: at(30)))
    }

    @Test("A circle that turns back mid-flight carries on from where it is")
    func reversesWithoutAJump() {
        var motion = CircleMotion(at: CGPoint(x: 40, y: 16), now: start)
        motion.setOut(true, at: start)
        let before = motion.progress.value(at: at(0.15))
        motion.setOut(false, at: at(0.15))
        #expect(abs(motion.progress.value(at: at(0.15)) - before) < 1e-9)
        motion.setOut(true, at: at(0.25))
        #expect(biggestStep(of: { motion.progress.value(at: $0) }, from: 0.25, to: 2) < 0.08)
    }

    @Test("Every spring ends without a visible last step, however far it goes", arguments: [
        SpringMotion.Tuning.emerge, .retract, .reflow, .hover, .cardOpen, .cardClose,
    ])
    func settlesSmoothly(tuning: SpringMotion.Tuning) {
        let spring = SpringMotion(from: 0, to: 320, velocity: 0, start: start, tuning: tuning)
        let end = spring.settlesAt.addingTimeInterval(-1e-4)
        #expect(abs(spring.value(at: end) - 320) < 0.5, "less than a pixel on a Retina display")
        #expect(spring.value(at: spring.settlesAt) == 320)
    }

    /// How far along the round circle of a real Dynamic Island was, by seconds since it set
    /// off, read off the frames of a recording of the iPhone 17 simulator (iOS 27).
    private static let recorded: [(tuning: SpringMotion.Tuning, places: [(seconds: Double, progress: Double)])] = [
        (.emerge, [(0.049, 0.081), (0.1, 0.366), (0.15, 0.618), (0.2, 0.805), (0.25, 0.927), (0.3, 0.992), (0.4, 1.049), (0.55, 1.033)]),
        (.retract, [(0.03, 0.057), (0.06, 0.195), (0.09, 0.366), (0.12, 0.528), (0.15, 0.675), (0.18, 0.797)]),
        (.reflow, [(0.15, 0.625), (0.2, 0.792), (0.25, 0.903), (0.3, 0.958), (0.4, 1), (0.551, 0.986)]),
        (.cardOpen, [(0.05, 0.148), (0.101, 0.404), (0.15, 0.632), (0.201, 0.799), (0.25, 0.907), (0.299, 0.962), (0.396, 1)]),
        (.cardClose, [(0.05, 0.157), (0.1, 0.411), (0.15, 0.64), (0.199, 0.809), (0.249, 0.914), (0.301, 0.971), (0.403, 0.994)]),
    ]

    @Test("Moves as the Dynamic Island does", arguments: recorded.indices)
    func followsTheRecording(index: Int) {
        let (tuning, places) = Self.recorded[index]
        let spring = SpringMotion(from: 0, to: 1, velocity: 0, start: start, tuning: tuning)
        for place in places {
            #expect(abs(spring.value(at: at(place.seconds)) - place.progress) < 0.04, "after \(place.seconds) s")
        }
    }

    @Test("A hidden circle moves unseen; one that is out glides")
    func moves() {
        var motion = CircleMotion(at: CGPoint(x: 40, y: 16), now: start)
        motion.move(to: CGPoint(x: 90, y: 16), at: start)
        #expect(motion.place(at: start).x == 90)
        motion.setOut(true, at: start)
        motion.move(to: CGPoint(x: 40, y: 16), at: at(2))
        #expect(motion.place(at: at(2)).x == 90)
        #expect(biggestStep(of: { motion.place(at: $0).x }, from: 2, to: 4) < 6)
        #expect(motion.place(at: at(4)).x == 40)
    }
}

@Suite("Watch toggles")
struct WatchToggleTests {
    private func claudePrompt(_ session: String) -> AgentEvent {
        .hook(HookEvent(kind: .claude, name: .userPromptSubmit, sessionID: session, cwd: "/tmp/repo"))
    }

    private func codexStart(_ thread: String) -> AgentEvent {
        .codex(CodexEvent(threadID: thread, kind: .taskStarted))
    }

    @Test("Events know which agent they are about")
    func eventKinds() {
        #expect(claudePrompt("a").kind == .claude)
        #expect(codexStart("t").kind == .codex)
        #expect(AgentEvent.claudeRegistry([]).kind == .claude)
        #expect(AgentEvent.claudeTranscript(sessionID: "a", signal: .planReady).kind == .claude)
        let codexHook = AgentEvent.hook(HookEvent(kind: .codex, name: .stop, sessionID: "t", cwd: "/tmp"))
        #expect(codexHook.kind == .codex)
    }

    @Test("Switching an agent off retires only its sessions")
    func retireAllByKind() {
        var reducer = SessionReducer()
        reducer.apply(claudePrompt("a"))
        reducer.apply(claudePrompt("b"))
        reducer.apply(codexStart("t"))

        reducer.retireAll(kind: .claude)
        #expect(reducer.session(id: "claude:a")?.isRetiring == true)
        #expect(reducer.session(id: "claude:b")?.isRetiring == true)
        #expect(reducer.session(id: "codex:t")?.isRetiring == false)
    }

    @Test("Switching it back on clears the retiring sessions so a fresh scan can bring them back")
    func dropRetiringByKind() {
        var reducer = SessionReducer()
        reducer.apply(claudePrompt("a"))
        reducer.apply(codexStart("t"))
        reducer.retireAll(kind: .claude)
        reducer.dismiss(id: "codex:t")

        reducer.dropRetiring(kind: .claude)
        #expect(reducer.session(id: "claude:a") == nil)
        #expect(reducer.session(id: "codex:t")?.isRetiring == true, "the other agent is left alone")

        reducer.apply(claudePrompt("a"))
        let revived = reducer.session(id: "claude:a")
        #expect(revived?.isRetiring == false)
        #expect(revived?.status == .working)
    }
}
