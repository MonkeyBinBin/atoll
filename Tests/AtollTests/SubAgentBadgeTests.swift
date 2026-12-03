import AtollCore
import Testing
@testable import Atoll

@MainActor
@Suite("Sub-agent count badge")
struct SubAgentBadgeTests {
    @Test("colored by Working first, then an unread Done, then the rest")
    func lead() {
        let read = Agent(address: "r", state: .done, acknowledged: true)
        let unread = Agent(address: "u", state: .done)
        let working = Agent(address: "w", state: .working)
        let idle = Agent(address: "i", state: .idle)
        #expect(SubAgentCountBadge.lead([idle, read, unread, working])?.address == "w")
        #expect(SubAgentCountBadge.lead([idle, read, unread])?.address == "u")
        #expect(SubAgentCountBadge.lead([read, idle])?.address == "r")
        #expect(SubAgentCountBadge.lead([]) == nil)
    }

    @Test("counts 1–9, then shows a plus")
    func glyph() {
        #expect(SubAgentCountBadge.glyph(count: 1) != SubAgentCountBadge.glyph(count: 2))
        #expect(SubAgentCountBadge.glyph(count: 10) == SubAgentCountBadge.glyph(count: 42))
        #expect(SubAgentCountBadge.glyph(count: 9) != SubAgentCountBadge.glyph(count: 10))
    }
}
