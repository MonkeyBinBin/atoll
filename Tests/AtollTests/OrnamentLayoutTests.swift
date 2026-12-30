import AtollCore
import Foundation
import Testing
@testable import Atoll

@Suite("Ornament layout")
struct OrnamentLayoutTests {
    private func agent(_ id: String, _ state: AgentState = .working, space: String? = nil) -> Agent {
        var agent = Agent(address: id, name: id, tool: .claudeCode, state: state)
        agent.spaceID = space
        agent.spaceName = space
        return agent
    }

    @Test("a sandbar per space, in a place that doesn't depend on who needs you")
    func stable() {
        let calm = OrnamentLayout.compute([agent("a", space: "web"), agent("b", space: "web"), agent("c", space: "api"), agent("d")])
        let waiting = OrnamentLayout.compute([agent("b", .needsYou(.permission), space: "web"), agent("a", space: "web"), agent("c", space: "api"), agent("d")])
        #expect(calm.islands.map(\.id) == ["api", "web", ""])
        #expect(calm.islands == waiting.islands)
        #expect(calm.extent == waiting.extent)
        // Whoever waits steps toward the viewer.
        #expect(waiting.feet["b"]!.y > waiting.feet["a"]!.y)
    }

    @Test("everyone stands on sand, nobody on somebody else, for any number of agents")
    func spots() {
        for count in 1...14 {
            let agents = (0..<count).map { agent("t\($0)", space: ["web", "api", "ops", "x", "y"][$0 % 5]) }
            let layout = OrnamentLayout.compute(agents)
            #expect(layout.feet.count == count)
            for (id, feet) in layout.feet {
                #expect(layout.islands.contains { pow((feet.x - $0.center.x) / $0.rx, 2) + pow((feet.y - $0.center.y) / $0.ry, 2) < 1 })
                #expect(!layout.feet.contains { $0.key != id && abs($0.value.x - feet.x) < 10 && abs($0.value.y - feet.y) < 8 })
            }
        }
    }

    @Test("no agents: one empty sandbar; easing arrives at the target")
    func easing() {
        var layout = OrnamentLayout.compute([])
        #expect(layout.islands.count == 1)
        let target = OrnamentLayout.compute([agent("a", space: "web"), agent("b")])
        for _ in 0..<60 { layout = layout.eased(to: target, by: 0.25) }
        #expect(layout == target)
    }
}
