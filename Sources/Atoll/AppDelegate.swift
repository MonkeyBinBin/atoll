import AppKit
import AtollCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated static let herdrBundleID = "dev.herdr.app"
    nonisolated static let cmuxBundleID = "com.cmuxterm.app"

    private var settings: AppSettings!
    private var client: HerdrClient!
    private var store: AgentStore!
    private var model: IslandModel!
    private var island: IslandController!
    /// Only in window style.
    private var mainWindow: MainWindowController?
    /// Only in ornament style (prototype).
    private var ornament: OrnamentController?
    private var menuBar: MenuBarController!
    private var notifier: Notifier!
    private var settingsWindow: NSWindow?
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let demo = DemoMode.isOn
        settings = demo ? AppSettings(defaults: UserDefaults(suiteName: DemoMode.defaultsSuite)!) : AppSettings()
        let core = CoreRPCAdapter(
            appRunning: {
                !NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.herdrBundleID).isEmpty
            },
            activateApp: {
                DispatchQueue.main.async {
                    NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.herdrBundleID).first?.activate()
                }
            }
        )
        client = demo ? DemoClient() : core
        store = demo ? AgentStore(clients: [(.core, client)], scheduler: LiveScheduler()) : AgentStore(clients: [
            (.core, client),
            (.herdrCLI, HerdrCLIAdapter()),
            (.cmux, CmuxAdapter(
                appRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.cmuxBundleID).isEmpty },
                activateApp: {
                    DispatchQueue.main.async {
                        NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.cmuxBundleID).first?.activate()
                    }
                }
            )),
        ], scheduler: LiveScheduler())
        store.showUnreportedTerminals = settings.showUnreportedTerminals
        model = IslandModel(store: store, settings: settings)
        island = IslandController(model: model, settings: settings, client: client)
        menuBar = MenuBarController(store: store, settings: settings,
                                    openSettings: { [weak self] in self?.showSettings() },
                                    openToday: { [weak self] in self?.showToday() },
                                    showWindow: { [weak self] in self?.surface() })
        notifier = Notifier(settings: settings, store: store) { [weak self] address, draft in
            if let draft { self?.model.draftPrefill[address] = draft }
            self?.surface()
            self?.model.openPanel(address)
        }
        store.onTransition = { [weak self] agent, from in
            self?.notifier.handle(agent, from: from)
            self?.island.handleTransition(agent, from: from)
        }
        store.onSharedTree = { [weak self] agent in self?.island.handleSharedTree(agent) }
        store.onWaitingDetails = { [weak self] agent in self?.notifier.waitingDetails(agent) }
        store.worktreeCreator = GitWorktreeCreator()
        if !demo {
            store.cachedSpaces = settings.herdrSpaceCache
            store.pendingSpaceNames = settings.pendingSpaceNames
            store.onSpacesCached = { [weak self] spaces in self?.settings.herdrSpaceCache = spaces }
            store.onPendingSpaceNamesChanged = { [weak self] names in self?.settings.pendingSpaceNames = names }
            // Saves what the detector knows when the save runs, not the commands it was called with: these
            // tasks may run out of order, and an older list must not win.
            let detector = AgentCLIDetector(clis: model.agentCLIs, saved: settings.detectedAgentCLIs, onDetected: { [weak self] _ in
                Task { @MainActor in
                    guard let self, let known = await self.model.agentCLIDetector.lastKnown else { return }
                    self.settings.detectedAgentCLIs = known.map(\.command)
                }
            })
            model.agentCLIDetector = detector
        }
        // Demo mode too: the panel already reads Settings CLIs through the model.
        store.agentCLIs = model.agentCLIs
        var listVersion = 0
        if demo {
            // Demo mode keeps the default detector, made with the catalog only. Versioned like the updates below,
            // so a Settings change can't be undone by this one arriving late.
            listVersion += 1
            let version = listVersion
            Task { [detector = model.agentCLIDetector, clis = model.agentCLIs] in
                await detector.update(clis: clis, version: version)
            }
        }
        settings.onCustomAgentCLIsChanged = { [weak self] custom in
            guard let self else { return }
            let clis = AgentCLI.merged(custom: custom)
            model.agentCLIs = clis
            store.agentCLIs = clis
            listVersion += 1
            let version = listVersion
            let detector = model.agentCLIDetector
            Task { await detector.update(clis: clis, version: version, redetect: true) }
        }
        store.onWorktreeCreated = { [weak self] path in self?.settings.rememberFolder(path) }
        store.onLaunchFinished = { [weak self] succeeded in
            guard let self, let recipe = self.model.pendingLaunchRecipe else { return }
            // Either way it no longer belongs to a launch in progress; only one that went out is remembered.
            self.model.pendingLaunchRecipe = nil
            if succeeded { self.settings.recordLaunch(recipe) }
        }
        island.debugHook?.onOther = { [weak self] parts, dir in
            // `boat t1 t2`, `lantern t6 t1`, `terminal`
            if parts.count > 2, let kind: OrnamentEffect.Kind = ["boat": .boat, "lantern": .lantern][parts[0]] {
                self?.ornament?.send(kind, from: parts[1], to: parts[2])
            } else if parts.first == "terminal" {
                self?.ornament?.showTerminal()
            } else {
                self?.notifier.debugCommand(parts, dir: dir)
            }
        }
        store.onNotifyWhenDone = { [weak self] agent in self?.notifier.notifyWhenDone(agent) }
        store.onQueuedSent = { [weak self] agent in self?.island.handleQueuedSent(agent) }
        store.onQueuedFailed = { [weak self] address, text in self?.model.draftPrefill[address] = text }
        store.onAutoAdvance = { [weak self] next in self?.model.autoAdvance(to: next) }
        store.onAllClear = { [weak self] in self?.model.showAllClear() }
        store.onReminder = { [weak self] agent, waited in
            self?.notifier.remind(agent, waited: waited)
            self?.island.handleReminder(agent)
        }

        watchHerdrApp()
        // `kill` (SIGTERM) skips applicationWillTerminate: stop sources first, then quit.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.store?.stop() }
            exit(0)
        }
        term.resume()
        sigterm = term
        NotificationCenter.default.addObserver(forName: .atollShowSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showSettings() }
        }
        // The timeline's midnight timer doesn't count while asleep, and the day depends on the time zone.
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.store.rollOverTimeline() }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.rollOverTimeline() }
        }
        trackChanges { [weak self] in self?.applySettings() }
        trackChanges { [weak self] in self?.validateModel() }
        settings.onDisplayStyleChanged = { [weak self] in
            guard let self else { return }
            model.displayStyleChanged()
            // Shown in the new style even if the old one was hidden.
            settings.islandVisible = true
            // After the Settings picker or menu that changed it is done with its event.
            DispatchQueue.main.async { [weak self] in self?.applyDisplayStyle() }
        }
        // The ornament is a demo-mode prototype.
        if settings.displayStyle == .ornament, !demo { settings.displayStyle = .island }
        if !model.onIsland { applyDisplayStyle() }
        store.start()
    }

    /// Dock icon or window clicked open again (window style only: the island has no Dock icon).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard mainWindow != nil else { return true }
        surface()
        return false
    }

    /// Shows the island, or brings the window to the front.
    private func surface() {
        settings.islandVisible = true
        mainWindow?.present()
    }

    /// Window style is a regular app (Dock icon, menus, a window); island style a menu bar accessory without them.
    private func applyDisplayStyle() {
        let style = settings.displayStyle
        guard (style == .window) != (mainWindow != nil) || (style == .ornament) != (ornament != nil) else { return }
        let settingsOpen = settingsWindow?.isVisible == true
        if mainWindow != nil, style != .window {
            mainWindow?.tearDown()
            mainWindow = nil
            NSApp.mainMenu = nil
            NSApp.setActivationPolicy(.accessory)
        }
        if ornament != nil, style != .ornament {
            ornament?.tearDown()
            ornament = nil
        }
        switch style {
        case .window:
            NSApp.mainMenu = MainMenu.make(settingsTarget: self, settingsAction: #selector(showSettings))
            NSApp.setActivationPolicy(.regular)
            let controller = MainWindowController(model: model, settings: settings, client: client)
            mainWindow = controller
            island.debugHook?.panel = controller.window
            surface()
        case .ornament:
            let controller = OrnamentController(model: model, settings: settings, client: client)
            ornament = controller
            island.debugHook?.panel = controller.window
        case .island:
            island.restoreDebugTarget()
        }
        // Changing the policy can drop the app's windows behind others: keep Settings, where it was changed, in front.
        if settingsOpen {
            DispatchQueue.main.async { [weak self] in self?.showSettings() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Ends the `cmux events` child and closes sockets.
        store?.stop()
    }

    private func applySettings() {
        if store.showUnreportedTerminals != settings.showUnreportedTerminals {
            store.setShowUnreportedTerminals(settings.showUnreportedTerminals)
        }
        store.autoAdvance = settings.autoAdvance
        store.timelineEnabled = settings.todayTimeline
        if store.wantsTranscript != settings.messagesOnly { store.wantsTranscript = settings.messagesOnly }
        if (store.changeProbe != nil) != settings.changeSummary {
            store.changeProbe = settings.changeSummary ? (DemoMode.isOn ? DemoGit() as any ChangeProbing : GitProbe()) : nil
            store.changeInspector = settings.changeSummary ? (DemoMode.isOn ? DemoGit() as any ChangeInspecting : GitProbe()) : nil
        }
        if (store.treeProbe != nil) != settings.sharedTreeWarning {
            store.treeProbe = settings.sharedTreeWarning ? (DemoMode.isOn ? DemoGit() as any WorkingTreeProbing : GitProbe()) : nil
        }
        store.noOutputThreshold = settings.noOutputMinutes > 0 ? TimeInterval(settings.noOutputMinutes * 60) : nil
        store.reminderDelay = settings.reminderMinutes > 0 ? TimeInterval(settings.reminderMinutes * 60) : nil
        HotKeyCenter.shared.register(id: 1, settings.listHotKey) { [weak self] in
            guard let self else { return }
            if let mainWindow = self.mainWindow {
                mainWindow.toggle()
            } else {
                self.settings.islandVisible = true
                self.model.toggleList()
            }
        }
        HotKeyCenter.shared.register(id: 2, settings.waitingHotKey) { [weak self] in
            guard let self else { return }
            self.surface()
            self.model.openEarliestWaiting()
        }
        _ = settings.displayID
        // Outside this tracking scope: refreshScreen reads island state (mode, agents) that must not
        // re-run applySettings, or the island would re-target its screen on every expand.
        DispatchQueue.main.async { [weak self] in self?.island?.refreshScreen() }
    }

    private func validateModel() {
        _ = store.agents
        model.validate()
    }

    private func watchHerdrApp() {
        refreshHerdrApp()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshHerdrApp() }
            }
        }
    }

    private func refreshHerdrApp() {
        store.herdrAppRunning = DemoMode.isOn || !NSRunningApplication.runningApplications(withBundleIdentifier: Self.herdrBundleID).isEmpty
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "Atoll Settings"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(store: store, settings: settings).environment(settings))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        // The window is reused: tell its view to re-read what may have changed while it was closed.
        NotificationCenter.default.post(name: .atollSettingsShown, object: nil)
    }

    /// Today's finished turns: a pane, like the list and the launch form.
    private func showToday() {
        surface()
        model.openToday()
    }
}

extension Notification.Name {
    /// Posted each time the Settings window is shown.
    static let atollSettingsShown = Notification.Name("AtollSettingsShown")
}
