import Foundation

/// A prompt an agent got, and the terminal it came from (nil = typed by the user).
struct ReceivedPrompt: Equatable, Sendable {
    var from: String?
    var at: Date
}

/// Tells when one agent wrote to another. Herdr doesn't report messages, but the receiver's transcript names the
/// sender, so it is looked at once when a turn starts. Nothing is read while nobody listens, and a message that
/// lands in the middle of a turn goes unnoticed.
@MainActor
final class MessageTracker {
    /// Set = watch.
    var onMessage: (@MainActor (_ from: String, _ to: String) -> Void)?
    /// The prompts an agent got since then.
    var read: @MainActor (_ address: String, _ since: Date) async -> [ReceivedPrompt] = { _, _ in [] }

    private let scheduler: IslandScheduler
    /// The prompt may be written a moment after the status changes: looks again until there is one.
    static let delays: [TimeInterval] = [1, 2, 4]
    /// How far before the status change its prompt may have been written.
    static let slack: TimeInterval = 10
    private var timers: [String: ScheduledAction] = [:]
    /// The latest look per agent: an older one still reading is thrown away.
    private var tokens: [String: Int] = [:]
    private var nextToken = 0
    /// The last prompt already accounted for: the slack may reach back into the turn before.
    private var seen: [String: Date] = [:]

    init(scheduler: IslandScheduler) {
        self.scheduler = scheduler
    }

    var addresses: Set<String> { Set(tokens.keys).union(seen.keys) }

    /// Follows a live transition.
    func track(_ agent: Agent, from previous: AgentState?) {
        guard onMessage != nil, agent.tool != .generic, agent.state == .working, let previous else { return }
        switch previous {
        // Still the same turn.
        case .working, .starting, .needsYou: return
        case .done, .idle, .error, .exited, .unknown: break
        }
        nextToken += 1
        tokens[agent.address] = nextToken
        look(agent.address, since: scheduler.now.addingTimeInterval(-Self.slack), attempt: 0, token: nextToken)
    }

    func remove(_ address: String) {
        timers.removeValue(forKey: address)?.cancel()
        tokens[address] = nil
        seen[address] = nil
    }

    private func look(_ address: String, since: Date, attempt: Int, token: Int) {
        timers.removeValue(forKey: address)?.cancel()
        guard Self.delays.indices.contains(attempt) else { return }
        timers[address] = scheduler.schedule(after: Self.delays[attempt]) { [weak self] in
            guard let self else { return }
            Task {
                let prompts = await self.read(address, since).filter { $0.at > self.seen[address] ?? .distantPast }
                guard self.tokens[address] == token else { return }
                guard let last = prompts.map(\.at).max() else {
                    self.look(address, since: since, attempt: attempt + 1, token: token)
                    return
                }
                self.seen[address] = last
                for sender in prompts.compactMap(\.from) where sender != address { self.onMessage?(sender, address) }
            }
        }
    }
}
