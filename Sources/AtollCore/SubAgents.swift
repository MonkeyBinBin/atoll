import Foundation

/// Sub-agents (terminals started from inside another one) shown with the agent that started them: right under
/// it in the list, folded into it on the collapsed island.
public enum SubAgents {
    /// Each nested agent's family root: its top-most ancestor among `agents`, walking only through shown
    /// agents in the same space. An agent whose parent isn't shown (or sits in another space), or whose
    /// ancestry loops back on itself, is top-level and not in the map.
    public static func roots(_ agents: [Agent]) -> [String: String] {
        let byAddress = Dictionary(agents.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: String] = [:]
        for agent in agents {
            var current = agent
            var seen: Set<String> = [agent.address]
            var looped = false
            while let parentAddress = current.parent, let parent = byAddress[parentAddress],
                  parent.spaceID == current.spaceID {
                guard seen.insert(parentAddress).inserted else {
                    looped = true
                    break
                }
                current = parent
            }
            if !looped, current.address != agent.address { result[agent.address] = current.address }
        }
        return result
    }

    /// `agents` with each family together: the root, then its sub-agents in their own order. Families keep the
    /// position of their first member, so a priority-sorted list puts the family of whoever needs you first.
    public static func familyOrder(_ agents: [Agent]) -> [Agent] {
        let roots = roots(agents)
        guard !roots.isEmpty else { return agents }
        var order: [String] = []
        var members: [String: [Agent]] = [:]
        for agent in agents {
            let root = roots[agent.address] ?? agent.address
            if members[root] == nil { order.append(root) }
            members[root, default: []].append(agent)
        }
        return order.flatMap { root in
            let family = members[root] ?? []
            return family.filter { $0.address == root } + family.filter { $0.address != root }
        }
    }

    /// The collapsed island's characters: sub-agents that don't need attention fold into their root (by root
    /// address, in order); one that needs you or failed keeps its own character. Order is kept.
    public static func fold(_ agents: [Agent]) -> (shown: [Agent], folded: [String: [Agent]]) {
        let roots = roots(agents)
        guard !roots.isEmpty else { return (agents, [:]) }
        var shown: [Agent] = []
        var folded: [String: [Agent]] = [:]
        for agent in agents {
            if let root = roots[agent.address], !agent.state.needsAttention {
                folded[root, default: []].append(agent)
            } else {
                shown.append(agent)
            }
        }
        return (shown, folded)
    }
}
