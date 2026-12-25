import SwiftUI

/// Below the fold of a card: the question or plan Claude is waiting on, what it has
/// been doing, and a field for the next message.
struct CardDetails: View {
    let model: IslandModel
    let session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.asks[session.id]?.ask {
            case .questions(let questions): QuestionForm(model: model, id: session.id, questions: questions)
            case .plan(let plan): PlanReview(model: model, session: session, plan: plan)
            case nil: EmptyView()
            }
            Timeline(items: model.activity[session.id] ?? [], kind: session.kind)
                .frame(maxHeight: .infinity)
            MessageBar(model: model, id: session.id)
        }
        .padding(.horizontal, 13)
        .padding(.top, 8)
        .padding(.bottom, 11)
    }
}

// MARK: - Questions

/// AskUserQuestion, answered here. A single question with a single answer goes as soon
/// as an option is clicked; anything more is picked, then sent.
private struct QuestionForm: View {
    let model: IslandModel
    let id: String
    let questions: [AgentQuestion]

    private var sendsOnClick: Bool { questions.count == 1 && !questions[0].multiSelect }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(text: questions.count == 1 ? "Claude is asking" : "Claude is asking \(questions.count) things",
                         symbol: "questionmark.bubble.fill", color: IslandStyle.question)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(questions, id: \.question, content: block)
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)

            if !sendsOnClick {
                Button("Send answers") { model.answer(id, with: model.pickedAnswers(id, to: questions)) }
                    .buttonStyle(CardButtonStyle(tint: IslandStyle.question, prominent: true))
                    .disabled(questions.contains { picked($0).isEmpty })
            }
        }
        .padding(9)
        .background(IslandStyle.question.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func picked(_ question: AgentQuestion) -> Set<String> { model.picks[id]?[question.question] ?? [] }

    private func choose(_ label: String, for question: AgentQuestion) {
        if sendsOnClick { return model.answer(id, with: [question.question: label]) }
        model.picks[id, default: [:]][question.question] = question.multiSelect ? picked(question).symmetricDifference([label]) : [label]
    }

    private func block(_ question: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let header = question.header, !header.isEmpty {
                    Text(header)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(IslandStyle.question)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(IslandStyle.question.opacity(0.16), in: Capsule())
                }
                Text(question.question)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(question.options, id: \.label) { option in
                let isPicked = picked(question).contains(option.label)
                Button { choose(option.label, for: question) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: question.multiSelect ? (isPicked ? "checkmark.square.fill" : "square")
                              : isPicked ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isPicked ? IslandStyle.question : .white.opacity(0.4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                            if let description = option.description, !description.isEmpty {
                                Text(description)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.white.opacity(0.48))
                            }
                        }
                        .lineLimit(2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isPicked ? IslandStyle.question.opacity(0.18) : .white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Plan

/// ExitPlanMode, reviewed here: the plan itself, and the ways to say yes. Asking for
/// changes goes through the message field below.
private struct PlanReview: View {
    let model: IslandModel
    let session: AgentSession
    let plan: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(text: "Plan ready for review", symbol: "list.bullet.clipboard.fill", color: IslandStyle.plan)
            ScrollView {
                Text(Self.render(plan))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
            // A long plan fades at the fold, so it reads as more to scroll.
            .mask { fade(.bottom, height: 12) }

            HStack(spacing: 6) {
                Button("Approve") { model.approvePlan(session.id, acceptEdits: false) }
                    .buttonStyle(CardButtonStyle(tint: IslandStyle.plan, prominent: true))
                // The Claude app ignores a mode set by a hook, so only a terminal
                // session is offered one.
                if session.host == .terminal {
                    Button("Approve, auto-accept edits") { model.approvePlan(session.id, acceptEdits: true) }
                        .buttonStyle(CardButtonStyle(tint: IslandStyle.plan, prominent: false))
                }
            }
        }
        .padding(9)
        .background(IslandStyle.plan.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Plans are Markdown. Headings turn bold and list marks become bullets, line by
    /// line; bold, italics, and code inside a line render as usual.
    private static func render(_ plan: String) -> AttributedString {
        plan.components(separatedBy: "\n").map { raw in
            let heading = raw.firstMatch(of: /^#{1,6}\s+/)
            let line = heading.map { String(raw[$0.range.upperBound...]) }
                ?? raw.replacing(/^(\s*)[-*]\s+/) { "\($0.1)\u{2022} " }
            var part = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(line)
            if heading != nil {
                part.font = .system(size: 11, weight: .semibold)
                part.foregroundColor = .white
            }
            return part
        }.reduce(into: AttributedString()) { $0 += $0.characters.isEmpty ? $1 : AttributedString("\n") + $1 }
    }
}

// MARK: - Timeline

/// What the agent has been doing, newest at the bottom.
private struct Timeline: View {
    let items: [ActivityItem]
    let kind: AgentKind
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "Activity", symbol: "clock.arrow.circlepath", color: .white.opacity(0.5))
            if items.isEmpty {
                Text("Nothing yet. What the agent reads, runs, and says shows up here.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(items.enumerated()), id: \.offset) { row($1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .scrollIndicators(.never)
                // Stays on the newest row as rows arrive, and as a question squeezes in
                // above, unless the user has scrolled up to read.
                .scrollPosition($position)
                .onScrollGeometryChange(for: Reach.self) {
                    Reach(offset: $0.contentOffset.y, end: max(0, $0.contentSize.height - $0.containerSize.height))
                } action: { old, new in
                    if isAtEnd, new.end > old.end { position.scrollTo(edge: .bottom) } else { isAtEnd = new.isAtEnd }
                }
                // Older rows fade out under the label rather than being cut in half.
                .mask { fade(.top, height: 9) }
            }
        }
    }

    /// How far down the list is, and how far down it goes.
    private struct Reach: Equatable {
        var offset: CGFloat
        var end: CGFloat
        var isAtEnd: Bool { offset >= end - 2 }
    }

    private func row(_ item: ActivityItem) -> some View {
        let isSpoken = [.reply, .prompt].contains(item.kind)
        let (symbol, tint, words): (String, Color, Color) = switch item.kind {
        case .prompt: ("person.fill", .white.opacity(0.85), .white.opacity(0.95))
        case .sent: ("paperplane.fill", .white.opacity(0.85), .white.opacity(0.95))
        case .reply: ("sparkle", IslandStyle.brand(kind), .white.opacity(0.8))
        case .tool: ("chevron.right", .white.opacity(0.4), .white.opacity(0.55))
        case .note: ("info.circle", .white.opacity(0.4), .white.opacity(0.55))
        case .error: ("exclamationmark.triangle.fill", IslandStyle.error, IslandStyle.error.opacity(0.9))
        }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 12)
            Text(item.text)
                .font(.system(size: 10.5, design: item.kind == .tool ? .monospaced : .default))
                .foregroundStyle(words)
                .lineLimit(isSpoken ? 3 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Message field

/// The next message: sent now if the turn is over, queued if the agent is busy. While
/// a question or a plan is waiting, it answers that instead.
private struct MessageBar: View {
    let model: IslandModel
    let id: String
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let queued = model.queuedMessages[id] {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                    Text("Sends when Claude stops: \(queued)").lineLimit(1)
                    Spacer(minLength: 4)
                    Button { model.unqueue(id) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .help("Take it back")
                }
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.6))
            }
            if let notice = model.replyNotices[id] {
                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(IslandStyle.error)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                TextField("", text: Binding { model.drafts[id] ?? "" } set: { model.drafts[id] = $0 })
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .focused($isFocused)
                    .onSubmit(submit)
                    .onExitCommand { model.expand(nil) }
                    .disabled(!isEnabled)
                    // AppKit draws a field's own placeholder in its colors, not the card's.
                    .background(alignment: .leading) {
                        if (model.drafts[id] ?? "").isEmpty { Text(words.placeholder).foregroundStyle(.white.opacity(0.35)).lineLimit(1) }
                    }
                    .font(.system(size: 12))
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(canSubmit ? IslandStyle.claude : .white.opacity(0.25))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
            .padding(.leading, 10)
            .padding([.trailing, .vertical], 5)
            .background(.white.opacity(isEnabled ? 0.09 : 0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(isFocused ? 0.25 : 0.08))
            }

            if let hint = words.hint {
                Text(hint).font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
            }
        }
    }

    private var draft: String { (model.drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isEnabled: Bool {
        if model.asks[id] == nil, case .unavailable = model.replyRoute(for: id) { false } else { true }
    }

    private var canSubmit: Bool { isEnabled && !draft.isEmpty && !model.pasting.contains(id) }

    private var words: (placeholder: String, hint: String?) {
        switch model.asks[id]?.ask {
        case .plan: return ("Or tell Claude what to change\u{2026}", nil)
        case .questions: return ("Or type your own answer\u{2026}", nil)
        case nil: break
        }
        return switch model.replyRoute(for: id) {
        case .paste:
            ("Message this chat\u{2026}", model.pasting.contains(id) ? "Pasting into the chat in Claude\u{2026}"
                : "Return pastes it into this chat in Claude\(model.settings.pasteSends ? " and sends it" : "").")
        case .now: ("Message Claude\u{2026}", "Goes to Claude as your next message.")
        case .whenDone: ("Message Claude when it's done\u{2026}", "Claude is busy. This goes as soon as its turn ends.")
        case .unavailable(let reason): (reason, nil)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        switch model.asks[id]?.ask {
        case .plan: model.revisePlan(id, feedback: draft)
        case .questions(let questions): model.answer(id, with: model.pickedAnswers(id, to: questions, typed: draft))
        // The model clears the draft once the message has actually gone.
        case nil: return model.send(id, message: draft)
        }
        model.drafts[id] = nil
    }
}

// MARK: - Pieces

private struct SectionLabel: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(text.uppercased()).kerning(0.4)
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(color)
    }
}

/// A mask that shows everything but one edge, which fades out.
@MainActor
private func fade(_ edge: VerticalEdge, height: CGFloat) -> some View {
    let ramp = LinearGradient(colors: [.clear, .black], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
        .frame(height: height)
    return VStack(spacing: 0) {
        if edge == .top { ramp }
        Color.black
        if edge == .bottom { ramp }
    }
}

/// A small pill button in a card color: filled for the main action, tinted for the rest.
private struct CardButtonStyle: ButtonStyle {
    let tint: Color
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? .black : tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(prominent ? tint : tint.opacity(0.14), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Capsule())
    }
}
