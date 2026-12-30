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
