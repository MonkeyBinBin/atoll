import Foundation
import Testing
@testable import AtollCore

@Suite("Sub-agents")
struct SubAgentsTests {
    func agent(_ address: String, _ state: AgentState = .working, parent: String? = nil, space: String? = "sp1") -> Agent {
        var agent = Agent(address: address, tool: .claudeCode, state: state)
        agent.parent = parent
        agent.spaceID = space
        return agent
    }

    @Test("a sub-agent nests under its top-most shown ancestor in the same space")
    func roots() {
        let list = [
            agent("p"), agent("c", parent: "p"), agent("g", parent: "c"),
            agent("orphan", parent: "gone"), agent("away", parent: "p", space: "sp2"),
        ]
        #expect(SubAgents.roots(list) == ["c": "p", "g": "p"])
    }

    @Test("a parent cycle doesn't loop, and everyone on or under it stays top-level")
    func cycle() {
        let list = [agent("a", parent: "b"), agent("b", parent: "a"), agent("c", parent: "a")]
        #expect(SubAgents.roots(list).isEmpty)
        #expect(SubAgents.fold(list).shown.map(\.address) == ["a", "b", "c"])
    }

    @Test("families stay together at their first member's position, root first")
    func familyOrder() {
        // Priority-sorted: the waiting sub-agent comes first and brings its family up.
        let list = [agent("c", .needsYou(.permission), parent: "p"), agent("x", .idle), agent("p", .done), agent("d", .done, parent: "p")]
        #expect(SubAgents.familyOrder(list).map(\.address) == ["p", "c", "d", "x"])
    }

    @Test("without sub-agents the order is unchanged")
    func flat() {
        let list = [agent("b"), agent("a")]
        #expect(SubAgents.familyOrder(list).map(\.address) == ["b", "a"])
        #expect(SubAgents.fold(list).folded.isEmpty)
    }

    @Test("the island folds sub-agents into their root unless they need attention")
    func fold() {
        let list = [agent("p", .done), agent("c", .working, parent: "p"), agent("n", .needsYou(.permission), parent: "p"), agent("x", .idle)]
        let (shown, folded) = SubAgents.fold(list)
        #expect(shown.map(\.address) == ["p", "n", "x"])
        #expect(folded.mapValues { $0.map(\.address) } == ["p": ["c"]])
    }

    @Test("list sections keep each family together")
    func sections() {
        let list = [agent("c", parent: "p"), agent("x"), agent("p")]
        #expect(SpaceGrouping.listOrder(list).map(\.address) == ["p", "c", "x"])
        let flat = [agent("c", parent: "p", space: nil), agent("x", space: nil), agent("p", space: nil)]
        #expect(SpaceGrouping.listOrder(flat).map(\.address) == ["p", "c", "x"])
    }

    @Test("a terminal's parent decodes from the snapshot; empty means none")
    func decode() throws {
        let child = try JSONDecoder().decode(TerminalInfo.self, from: Data(#"{"address":"t9z","parent":"t9y"}"#.utf8))
        #expect(child.parent == "t9y")
        let top = try JSONDecoder().decode(TerminalInfo.self, from: Data(#"{"address":"t9y","parent":""}"#.utf8))
        #expect(top.parent == nil)
    }
}

@MainActor
@Suite("Sub-agents: store")
struct SubAgentsStoreTests {
    @Test("an agent carries its terminal's parent")
    func parent() async {
        let h = Harness()
        var child = term("t2", "working")
        child.parent = "t1"
        h.connect([term("t1", "done"), child])
        await settle()
        #expect(h.store.agent("t2")?.parent == "t1")
        #expect(h.store.agent("t1")?.parent == nil)
    }
}
