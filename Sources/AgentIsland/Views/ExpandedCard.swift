import SwiftUI

/// What a card reports about the working tree.
enum DiffState: Equatable {
    case loading
    /// The session's folder is not in a git repository.
    case unavailable
    case ready(DiffStat)
}

/// The card a circle pours into when clicked: what the agent is doing right now, how
/// much it has changed, and the mode it is in. Clicking the card opens the chat.
///
/// Its drop-down shows more: the question or plan the agent is waiting on, a timeline
/// of what it did, and a field for the next message.
struct ExpandedCard: View {
    let model: IslandModel
    let session: AgentSession
    /// 0 folded, 1 dropped down, on a spring.
    let details: Double

    private nonisolated static let summaryHeight: CGFloat = 102

    /// The card's size as it drops down. The spring can carry it a touch past the
    /// bottom, and the card stretches with it.
    nonisolated static func size(details: Double) -> CGSize {
        CGSize(width: 320, height: summaryHeight + 338 * max(0, details))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
                .frame(height: Self.summaryHeight, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture { model.open(id: session.id) }

            if details > 0.02 {
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 13)
                CardDetails(model: model, session: session)
                    .opacity(smoothstep(details, from: 0.5, to: 0.95))
            }
        }
    }

    private var summary: some View {
        let accent = IslandStyle.ring(for: session)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(IslandStyle.brand(session.kind)).frame(width: 6, height: 6)
                Text(session.repo.isEmpty ? session.kind.name : session.repo)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                if let branch = session.branch {
                    Text(branch).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 4)
                Chip(text: session.effortLabel, color: accent).monospaced()
            }

            Text(session.displayTitle)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))

            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                Text(session.statusLine).font(.system(size: 11)).truncationMode(.middle)
            }
            .foregroundStyle(accent)

            HStack(spacing: 8) {
                DiffLine(diff: session.cwd.isEmpty ? .unavailable : model.diffs[session.cwd] ?? .loading)
                if let mode = session.modeLabel { Chip(text: mode, color: .white.opacity(0.75)) }
                Spacer(minLength: 4)
                ElapsedText(session: session)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                Button { model.open(id: session.id) } label: {
                    Text("Open \(Image(systemName: "arrow.up.right"))")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
                AwakeButton(model: model, session: session)
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(model.awake.isOn(session.id) ? accent : .white.opacity(0.6))
                chevron
            }
            .padding(.top, 2)
        }
        .lineLimit(1)
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
    }

    private var symbol: String {
        if session.isRunningCommand {
            return session.command?.name == SlashCommand.compact ? "arrow.down.right.and.arrow.up.left" : "slash.circle"
        }
        return switch session.status {
        case .question: "questionmark.circle.fill"
        case .plan: "list.bullet.clipboard"
        case .error: "exclamationmark.triangle.fill"
        case .complete: "checkmark.circle.fill"
        case .working, .idle, .waiting: "bolt.fill"
        }
    }

    /// Drops the card down to show more, with a dot while something in there is
    /// waiting on the user.
    private var chevron: some View {
        let isOpen = model.detailsOpen
        return Button { model.setDetailsOpen(!isOpen) } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9.5, weight: .bold))
                .rotationEffect(.degrees(isOpen ? 180 : 0))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 20, height: 18)
                .background(.white.opacity(isOpen ? 0.16 : 0.1), in: Capsule())
                .overlay(alignment: .topTrailing) {
                    Circle().fill(IslandStyle.question)
                        .frame(width: 6, height: 6)
                        .offset(x: 1, y: -1)
                        .opacity(model.asks[session.id] != nil && !isOpen ? 1 : 0)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Show less" : "Show more: activity, replies, and answers")
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isOpen)
    }
}

/// `+128 −14  3 files`, in the colors a diff uses.
private struct DiffLine: View {
    let diff: DiffState

    var body: some View {
        HStack(spacing: 4) {
            switch diff {
            case .loading: Text("\u{2026}")
            case .unavailable: Text("No repo")
            case .ready(let stat) where stat.isEmpty: Text("No changes")
            case .ready(let stat):
                Text("+\(Self.compact(stat.added))").foregroundStyle(IslandStyle.complete)
                Text("\u{2212}\(Self.compact(stat.removed))").foregroundStyle(IslandStyle.error)
                Text("\(stat.files) file\(stat.files == 1 ? "" : "s")")
            }
        }
        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.45))
    }

    /// 1234 reads as 1.2k.
    private static func compact(_ value: Int) -> String {
        value < 1000 ? "\(value)" : String(format: "%.1fk", Double(value) / 1000)
    }
}

private struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
    }
}

/// How long a session has been in its current status, counting up.
struct ElapsedText: View {
    let session: AgentSession

    var body: some View {
        TimelineView(.periodic(from: session.statusChangedAt, by: 1)) {
            Text(session.elapsedText(now: $0.date)).monospacedDigit()
        }
    }
}
