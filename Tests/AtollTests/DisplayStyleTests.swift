import AtollCore
import Foundation
import Testing
@testable import Atoll

@Suite("Display style")
@MainActor
struct DisplayStyleTests {
    private let defaults: UserDefaults
    private let suite = "atoll.tests.\(UUID().uuidString)"

    init() { defaults = UserDefaults(suiteName: suite)! }

    private func model(_ style: DisplayStyle) -> IslandModel {
        let settings = AppSettings(defaults: defaults)
        settings.displayStyle = style
        let store = AgentStore(clients: [(.core, DemoClient())], scheduler: LiveScheduler())
        return IslandModel(store: store, settings: settings)
    }

    @Test("island by default; the choice is stored")
    func stored() {
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppSettings(defaults: defaults).displayStyle == .island)
        AppSettings(defaults: defaults).displayStyle = .window
        #expect(AppSettings(defaults: defaults).displayStyle == .window)
    }

    @Test("the window never collapses: closing, escaping and toggling all rest on the list")
    func windowRests() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = model(.window)
        #expect(model.mode == .list)
        model.openToday()
        model.collapse()
        #expect(model.mode == .list)
        model.openLaunch()
        model.escape()
        #expect(model.mode == .list)
        model.escape()
        #expect(model.mode == .list)
        model.toggleList()
        #expect(model.mode == .list)
        #expect(!model.hiddenByFullScreen)
    }

    @Test("switching starts from the new style's resting state and calls back once per change")
    func switching() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = model(.island)
        var changes = 0
        model.settings.onDisplayStyleChanged = {
            changes += 1
            model.displayStyleChanged()
        }
        #expect(model.mode == .collapsed)
        model.settings.displayStyle = .window
        #expect(model.mode == .list)
        model.openToday()
        model.settings.displayStyle = .island
        #expect(model.mode == .collapsed)
        model.settings.displayStyle = .island
        #expect(changes == 2)
    }

    @Test("animations stop while the window can't be seen")
    func animating() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = model(.window)
        #expect(model.animating)
        model.windowOnScreen = false
        #expect(!model.animating)
    }
}

/// A core whose agents the test sets.
private final class StagedClient: HerdrClient, Sendable {
    @MainActor private var onUpdate: (@MainActor (ClientUpdate) -> Void)?
    @MainActor private var seq: UInt64 = 1

    @MainActor func start(onUpdate: @escaping @MainActor (ClientUpdate) -> Void) {
        self.onUpdate = onUpdate
        onUpdate(.connected(CoreHello(generation: 1, version: "0.1.20", methods: AgentStore.requiredMethods)))
    }

    @MainActor func show(_ states: [(String, String)]) {
        seq += 1
        onUpdate?(.snapshot(seq: seq, terminals: states.map { address, state in
            TerminalInfo(address: address, name: nil, argv: ["claude"], cwd: "/tmp",
                         status: CoreStatus(state: state, app: "claude-code", kind: state == "blocked" ? "permission" : nil),
                         statusMs: 1, reported: true, turn: 1)
        }))
    }

    @MainActor func reconnect() {}
    @MainActor func stop() {}
    func read(terminal: String, lines: Int) async throws -> ReadOutput { ReadOutput(text: "", how: "history") }
    func send(terminal: String, text: String, force: Bool) async throws -> SendOutput { SendOutput(started: true) }
    func keys(terminal: String, keys: [String]) async throws {}
    func interrupt(terminal: String) async throws -> InterruptOutcome { .stopped }
    func templates() async throws -> [TemplateInfo] { [] }
    func isHerdrAppRunning() async -> Bool { false }
    func spaces() async throws -> [HerdrSpace] { [] }
    func launch(_ request: LaunchRequest) async throws -> LaunchOutput { throw HerdrError(kind: "test", message: "") }
    func focus(terminal: String) async throws {}
}

@Suite("List selection")
@MainActor
struct ListSelectionTests {
    @Test("the selection stays on its agent when the list reorders, and on nobody when that agent leaves",
          arguments: [DisplayStyle.island, .window])
    func followsAgent(style: DisplayStyle) {
        let suite = "atoll.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.displayStyle = style
        let client = StagedClient()
        let store = AgentStore(clients: [(.core, client)], scheduler: LiveScheduler())
        defer { store.stop() }
        let model = IslandModel(store: store, settings: settings)
        store.start()
        client.show([("t1", "blocked"), ("t2", "working")])
        model.showList()
        #expect(model.selectedAddress == "t1")

        // t2 now waits and t1 works: they swap rows.
        client.show([("t1", "working"), ("t2", "blocked")])
        model.validate()
        #expect(model.listAgents.map(\.address) == ["t2", "t1"])
        #expect(model.selectedAddress == "t1")
        #expect(model.selection == 1)

        client.show([("t2", "blocked")])
        model.validate()
        #expect(model.selection == nil)
        model.openSelected()
        #expect(model.mode == .list)
        model.moveSelection(1)
        #expect(model.selectedAddress == "t2")
    }
}
