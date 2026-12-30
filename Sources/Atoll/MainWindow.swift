import AppKit
import AtollCore
import SwiftUI

/// Window style: the panes in a regular desktop window, with the list always beside the open one.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let model: IslandModel
    private let settings: AppSettings
    private var keyMonitor: Any?

    init(model: IslandModel, settings: AppSettings, client: HerdrClient) {
        self.model = model
        self.settings = settings
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init()
        window.title = "Atoll"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 840, height: 420)
        // The panes are drawn for the island's black.
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(MainWindowView.background)
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: MainWindowView(model: model).environment(settings).environment(\.herdrClient, client))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        // Demo mode shares the bundle id: it must not move the real window.
        if !DemoMode.isOn { window.setFrameAutosaveName("AtollMainWindow") }
        window.delegate = self
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let unsafeEvent = event
            let handled = MainActor.assumeIsolated {
                guard let self else { return false }
                return KeyCommands(model: self.model, settings: self.settings).handle(unsafeEvent, in: self.window)
            }
            return handled ? nil : event
        }
    }

    /// Opens the window if needed and brings it to the front with the keyboard.
    func present() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The list hotkey: to the front, or, when already there, out of the way and back to the previous app.
    func toggle() {
        if NSApp.isActive, window.isKeyWindow {
            NSApp.hide(nil)
        } else {
            settings.islandVisible = true
            present()
        }
    }

    /// Back to the island.
    func tearDown() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        window.delegate = nil
        window.close()
        window.contentView = nil
    }

    /// Closing keeps the app (Dock and menu bar) running, like hiding the island.
    func windowWillClose(_ notification: Notification) {
        settings.islandVisible = false
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        let visible = window.occlusionState.contains(.visible)
        if model.windowOnScreen != visible { model.windowOnScreen = visible }
    }
}

struct MainWindowView: View {
    let model: IslandModel

    static let background = Color(red: 0.09, green: 0.09, blue: 0.09)

    var body: some View {
        // Off for the moment between switching to the island and this window closing.
        if model.windowed {
            HSplitView {
                VStack(spacing: 0) {
                    // With no agents the list itself says so.
                    if let offline = model.offlineText, !model.store.agents.isEmpty {
                        Label(offline, systemImage: "bolt.horizontal.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    AgentListView(model: model)
                }
                .frame(minWidth: 360, idealWidth: 380, maxWidth: 520, maxHeight: .infinity)
                detail
                    .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
            }
            .background(Self.background)
            .environment(\.colorScheme, .dark)
            .environment(\.islandAnimating, model.animating)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.mode {
        case .panel(let address):
            if let agent = model.store.agent(address) {
                AgentPanelView(model: model, agent: agent)
                    .id(address)
            } else {
                placeholder
            }
        case .launch:
            ScrollView {
                LaunchFormView(model: model)
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
            }
        case .today:
            TodayView(model: model)
        case .list, .collapsed:
            placeholder
        }
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Text("No agent selected")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("↑↓ select · ↩ open · ⌘1–9 jump · ⌘Y allow · ⌘N deny")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The app's menus in window style (island style has no menu bar of its own).
@MainActor
enum MainMenu {
    static func make(settingsTarget: AnyObject, settingsAction: Selector) -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        // No target: actions go to the key window's responders, then the app.
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }

        let settings = item("Settings…", settingsAction, ",")
        settings.target = settingsTarget
        _ = add("Atoll", [
            item("About Atoll", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            settings,
            .separator(),
            item("Hide Atoll", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Atoll", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = add("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
        ])
        NSApp.windowsMenu = add("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        return main
    }
}
