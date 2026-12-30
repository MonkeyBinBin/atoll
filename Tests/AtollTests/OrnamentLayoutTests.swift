import AtollCore
import Foundation
import Testing
@testable import Atoll

@Suite("Ornament layout")
struct OrnamentLayoutTests {
    private func agent(_ id: String, _ state: AgentState = .working, space: String? = nil, parent: String? = nil) -> Agent {
        var agent = Agent(address: id, name: id, tool: .claudeCode, state: state)
        agent.spaceID = space
        agent.spaceName = space
        agent.parent = parent
        return agent
    }

    @Test("an islet per agent, in a place that doesn't depend on who needs you")
    func stable() {
        let calm = OrnamentLayout.compute(OrnamentCrew([agent("a", space: "web"), agent("b", space: "web"), agent("c", space: "api"), agent("d")]))
        let waiting = OrnamentLayout.compute(OrnamentCrew([agent("b", .needsYou(.permission), space: "web"), agent("a", space: "web"), agent("c", space: "api"), agent("d")]))
        #expect(Set(calm.islands.map(\.id)) == ["a", "b", "c", "d"])
        #expect(calm.islands == waiting.islands)
        #expect(waiting.feet["b"]!.y > calm.feet["b"]!.y)
    }

    @Test("islets never touch, and everyone stands on their own, for any number of agents")
    func spots() {
        for count in 1...30 {
            let agents = (0..<count).map { i in
                agent("t\(i)", space: ["web", "api", "ops"][i / 5 % 3], parent: i % 5 == 0 ? nil : i % 5 == 4 ? "t\(i - 1)" : "t\(i / 5 * 5)")
            }
            let layout = OrnamentLayout.compute(OrnamentCrew(agents))
            #expect(layout.islands.count == count)
            for island in layout.islands {
                let feet = layout.feet[island.id]!
                #expect(pow((feet.x - island.center.x) / island.rx, 2) + pow((feet.y - island.center.y) / island.ry, 2) < 1)
                for other in layout.islands where other.id != island.id {
                    #expect(abs(other.center.x - island.center.x) > other.rx + island.rx || abs(other.center.y - island.center.y) > other.ry + island.ry)
                }
            }
        }
    }

    @Test("sub-agents get a bridge; at rest they are counted on the islet of whoever started them")
    func crew() {
        let agents = [
            agent("a", space: "web"), agent("b", space: "web", parent: "a"), agent("c", .idle, space: "web", parent: "a"),
            agent("d", space: "web", parent: "c"), agent("e", .error, space: "web", parent: "a"), agent("f", .idle, space: "web"),
        ]
        let crew = OrnamentCrew(agents)
        #expect(crew.shown.map(\.address) == ["a", "b", "d", "e", "f"])
        #expect(crew.folded.mapValues { $0.map(\.address) } == ["a": ["c"]])
        #expect(crew.parents == ["b": "a", "d": "a", "e": "a"])
        #expect(crew.host(of: "c") == "a")
        #expect(OrnamentLayout.compute(crew).bridges.count == 3)
        #expect(OrnamentCrew(agents, lingering: ["c"]).parents["c"] == "a")
    }

    @Test("a boat arrives, makes its receiver hop, and is over")
    func boat() {
        let layout = OrnamentLayout.compute(OrnamentCrew([agent("a", space: "web"), agent("b", space: "api")]))
        let start = Date()
        let effect = OrnamentEffect(kind: .boat, from: "a", to: "b", start: start)
        let depth: (CGPoint) -> Float = { p in
            Float(layout.islands.map { hypot(p.x - $0.center.x, p.y - $0.center.y) - $0.rx }.min()!)
        }
        let frames = (0..<300).map { effect.frame(at: start.addingTimeInterval(Double($0) / 15), in: layout, depth: depth) }
        #expect(frames.first??.marks.isEmpty == false)
        #expect(frames.contains { ($0?.hop ?? 0) > 0 })
        #expect(frames.last! == nil)
        #expect(OrnamentEffect(kind: .boat, from: "a", to: "gone", start: start).frame(at: start, in: layout, depth: depth) == nil)
    }

    @Test("no agents: one empty islet; easing arrives at the target")
    func easing() {
        var layout = OrnamentLayout.compute(OrnamentCrew([]))
        #expect(layout.islands.count == 1)
        let target = OrnamentLayout.compute(OrnamentCrew([agent("a", space: "web"), agent("b", space: "web", parent: "a")]))
        for _ in 0..<60 { layout = layout.eased(to: target, by: 0.25) }
        #expect(layout == target)
    }
}
