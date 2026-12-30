import AtollCore
import Testing
@testable import Atoll

@Suite("Agent speech")
struct AgentSpeechTests {
    private func agent(_ state: AgentState, says: String? = nil, preview: WaitingPreview? = nil) -> Agent {
        var agent = Agent(address: "t1", name: "t1", tool: .claudeCode, state: state)
        agent.statusMessage = says
        agent.waitingPreview = preview
        return agent
    }

    @Test("what it wants to do is quoted whole, apart from its words")
    func permission() {
        let speech = AgentSpeech(agent(.needsYou(.permission), preview: .init(title: "Bash: rm -rf dist", detail: "Clean the build")), reading: false)
        #expect(speech.words == "May I do this?")
        #expect(speech.request == "Bash: rm -rf dist")
        #expect(speech.requestDetail == "Clean the build")
        // Never an "ok?" without the thing itself.
        #expect(AgentSpeech(agent(.needsYou(.permission)), reading: false).words != "May I do this?")
    }

    @Test("a question is asked in its own words; otherwise its last ones")
    func words() {
        #expect(AgentSpeech(agent(.needsYou(.question), preview: .init(title: "Which database?")), reading: false).words == "Which database?")
        #expect(AgentSpeech(agent(.done, says: "Tests pass.\n"), reading: false).words == "Tests pass.")
        #expect(AgentSpeech(agent(.done, says: "  "), reading: false).words == "All done!")
        #expect(AgentSpeech(agent(.error, says: "Rate limited"), reading: false).words == "Something went wrong: Rate limited")
    }
}
