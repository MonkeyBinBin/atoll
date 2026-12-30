import AppKit
import AtollCore

/// Menu bar icon: waiting-count badge, Show/Hide Island (or Show Window), Switch to Window / Island, Today…,
/// Settings…, Quit. Nothing else.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store: AgentStore
    private let settings: AppSettings
    private let openSettings: () -> Void
    private let openToday: () -> Void
    private let showWindow: () -> Void
    private let styleItem = NSMenuItem(title: "Switch to Window", action: #selector(switchStyle), keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "Hide Island", action: #selector(toggleIsland), keyEquivalent: "")

    init(store: AgentStore, settings: AppSettings, openSettings: @escaping () -> Void, openToday: @escaping () -> Void,
         showWindow: @escaping () -> Void) {
        self.store = store
        self.settings = settings
        self.openSettings = openSettings
        self.openToday = openToday
        self.showWindow = showWindow
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        toggleItem.target = self
        menu.addItem(toggleItem)
        styleItem.target = self
        menu.addItem(styleItem)
        let todayItem = NSMenuItem(title: "Today…", action: #selector(showToday), keyEquivalent: "")
        todayItem.target = self
        menu.addItem(todayItem)
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Atoll", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        trackChanges { [weak self] in self?.render() }
    }

    private func render() {
        guard let button = item.button else { return }
        let waiting = store.waitingCount
        let offline = !store.isLive
        let icon: MenuBarIcon = offline ? .offline : (waiting > 0 ? .waiting : .idle)
        let image = icon.image
        image.accessibilityDescription = "Atoll"
        button.image = image
        button.imagePosition = .imageLeading
        button.title = waiting > 0 ? " \(waiting)" : ""
        button.toolTip = offline ? "Herdr offline" : (waiting > 0 ? "\(waiting) agent(s) need you" : "Atoll")
        updateTitles()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateTitles()
    }

    private func updateTitles() {
        let windowed = settings.displayStyle == .window
        let place = settings.displayStyle == .ornament ? "Atoll" : "Island"
        // The window may be open but behind others: always offer to bring it up (its close button hides it).
        toggleItem.title = windowed ? "Show Window" : settings.islandVisible ? "Hide \(place)" : "Show \(place)"
        styleItem.title = windowed ? "Switch to Island" : "Switch to Window"
    }

    @objc private func switchStyle() {
        settings.displayStyle = settings.displayStyle == .window ? .island : .window
    }

    @objc private func toggleIsland() {
        if settings.displayStyle == .window { showWindow() } else { settings.islandVisible.toggle() }
    }

    @objc private func showToday() {
        openToday()
    }

    @objc private func showSettings() {
        openSettings()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
