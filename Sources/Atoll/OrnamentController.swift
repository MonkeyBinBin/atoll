import AppKit
import AtollCore
import SwiftUI

/// What the floating atoll shows right now.
@MainActor
@Observable
final class OrnamentState {
    var image: CGImage?
    /// Canvas size in art pixels, and points per art pixel.
    var size: CGSize = .zero
    var scale = 3
    var layout = OrnamentLayout(islands: [], feet: [:])
    var agents: [Agent] = []
    var subAgents: [String: [Agent]] = [:]
    /// Boats and lanterns under way, and who is hopping (art pixels off the ground).
    var marks: [OrnamentEffect.Mark] = []
    var hops: [String: Int] = [:]
    /// The panel is on the old computer (`RetroComputer`) instead of in the character's speech bubble.
    var full = false
    /// Who is in the middle of a sentence: it nods along.
    var speaking: String?
    var hovered: String?
    /// The open card's tail, toward the character it's about.
    var tail: PixelFrame.Tail?
}

/// PROTOTYPE (demo mode only): the atoll as a desktop ornament. No frame, see-through around the water, sized by
/// its agents. Rests behind other windows, comes to the front while an agent needs you or a card is open.
/// Hover = info card, click a character = its panel, click the water = the list, drag = move, right-click = menu.
@MainActor
final class OrnamentController: NSObject {
    let window: NSPanel
    private let model: IslandModel
    private let settings: AppSettings
    private let state = OrnamentState()
    private let surface = OrnamentSurface()
    private let card: IslandPanel
    private let computer: IslandPanel
    private let hoverPanel: NSPanel
    private let bubblePanel: NSPanel
    private var target = OrnamentLayout(islands: [], feet: [:])
    private var timer: Timer?
    private var tick = 0
    private var crew = OrnamentCrew([])
    private var effects: [OrnamentEffect] = []
    /// Sub-agents that just finished, until when they keep their islets.
    private var lingering: [String: Date] = [:]
    private var demoTimer: Timer?
    private var field: (islands: [OrnamentLayout.Island], size: CGSize, values: [Float])?
    private var cardHeight: CGFloat = 200
    private var keyMonitor: Any?
    private var clickMonitors: [Any] = []
    private var previousApp: NSRunningApplication?
    private var hoverTask: DispatchWorkItem?
    private var waiting: Set<String> = []
    private var bubbleAgent: String?
    private var bubbleTask: DispatchWorkItem?
    private var closed = false
    /// The bottom center where the user dragged it; nil = never moved.
    private var placed: CGPoint?
    private var occlusionObserver: NSObjectProtocol?
    private var filePanelObservers: [NSObjectProtocol] = []
    private var computerObservers: [NSObjectProtocol] = []

    /// The card is above everything, like the island; bubbles and info cards just above the atoll.
    private static let cardLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    private static let popupLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    private static let restLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    init(model: IslandModel, settings: AppSettings, client: HerdrClient) {
        self.model = model
        self.settings = settings
        window = Self.panel(IslandPanel.self, title: "Atoll Ornament")
        card = Self.panel(IslandPanel.self, title: "Atoll Card")
        computer = Self.panel(IslandPanel.self, title: "Atoll Computer")
        hoverPanel = Self.panel(NSPanel.self, title: "Atoll Hover")
        bubblePanel = Self.panel(NSPanel.self, title: "Atoll Bubble")
        super.init()
        PaneBox.pixel = true
        placed = settings.ornamentPosition
        window.hasShadow = false
        hoverPanel.ignoresMouseEvents = true
        card.level = Self.cardLevel
        hoverPanel.level = Self.popupLevel
        bubblePanel.level = Self.popupLevel

        let host = NSHostingView(rootView: OrnamentView(state: state, model: model))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        surface.addSubview(host)
        window.contentView = surface
        surface.onMove = { [weak self] in self?.hover(at: $0) }
        surface.onClick = { [weak self] in self?.click(at: $0) }
        surface.onDragStart = { [weak self] in self?.hover(at: nil) }
        surface.onDrag = { [weak self] in self?.drag(to: $0) }
        surface.onDragEnd = { [weak self] in self?.savePosition() }
        surface.onMenu = { [weak self] in self?.makeMenu() }

        let cardHost = FirstMouseHostingView(rootView: OrnamentCard(model: model, state: state) { [weak self] height in
            guard let self, height > 0, height != self.cardHeight else { return }
            self.cardHeight = height
            self.placeCard()
        }.environment(settings).environment(\.herdrClient, client))
        cardHost.sizingOptions = []
        card.contentView = cardHost

        let computerHost = FirstMouseHostingView(rootView: RetroComputer(model: model, state: state)
            .environment(settings).environment(\.herdrClient, client))
        computerHost.sizingOptions = []
        computer.contentView = computerHost
        computer.styleMask.insert(.resizable)
        computer.minSize = RetroComputer.minSize
        // Over other apps' windows and the atoll, under the menu bar: it stays while you work elsewhere.
        computer.level = Self.popupLevel
        for name in [NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification] {
            computerObservers.append(NotificationCenter.default.addObserver(forName: name, object: computer, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.computer.isVisible else { return }
                    self.settings.computerFrame = self.computer.frame
                }
            })
        }

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                let visible = self.window.occlusionState.contains(.visible)
                if self.model.windowOnScreen != visible { self.model.windowOnScreen = visible }
            }
        }
        // The launch form's Finder dialog must not open underneath the card.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            filePanelObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard note.object is NSSavePanel else { return }
                // Once a closing dialog is no longer modal.
                DispatchQueue.main.async { [weak self] in
                    self?.card.level = NSApp.modalWindow is NSSavePanel ? .normal : Self.cardLevel
                }
            })
        }
        // Each observes only what it names: the work itself reads and writes the scene, which changes every tick.
        observe { model in
            _ = (model.store.agents, model.spaceFilter, model.store.isLive, model.animating, settings.ornamentScale)
        } then: { $0.agentsChanged() }
        observe { model in
            _ = (model.store.agents, model.isExpanded, settings.ornamentOnTop, settings.islandVisible)
        } then: { $0.applyVisibility() }
        observe { _ = $0.mode } then: { $0.applyCard() }
        observe { [state] _ in _ = state.full } then: {
            $0.applyCard()
            $0.applyVisibility()
        }
        if DemoMode.isOn { startDemoTraffic() }
    }

    /// Prototype: traffic to look at. Real messages will come from the receivers' transcripts.
    private func startDemoTraffic() {
        let trips: [(OrnamentEffect.Kind, String, String)] = [
            (.boat, "t1", "t2"), (.lantern, "t6", "t1"), (.boat, "t2", "t1"), (.boat, "t4", "t5"), (.lantern, "t7", "t1"), (.boat, "t6", "t7"),
        ]
        var next = 0
        demoTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let (kind, from, to) = trips[next % trips.count]
                next += 1
                self?.send(kind, from: from, to: to)
            }
        }
    }

    private func observe(_ read: @escaping @MainActor (IslandModel) -> Void, then act: @escaping @MainActor (OrnamentController) -> Void) {
        act(self)
        trackChanges { [weak self] in
            guard let self, !self.closed else { return }
            read(self.model)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed else { return }
                act(self)
            }
        }
    }

    private static func panel<P: NSPanel>(_ type: P.Type, title: String) -> P {
        let panel = P(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.level = .floating
        return panel
    }

    func tearDown() {
        closed = true
        PaneBox.pixel = false
        timer?.invalidate()
        demoTimer?.invalidate()
        removeMonitors()
        hoverTask?.cancel()
        bubbleTask?.cancel()
        (filePanelObservers + computerObservers).forEach(NotificationCenter.default.removeObserver)
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        for panel in [window, card, computer, hoverPanel, bubblePanel] {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        model.windowOnScreen = true
    }

    // MARK: Scene

    private func agentsChanged() {
        guard !closed else { return }
        let agents = SpaceGrouping.islandAgents(model.store.agents, filter: model.spaceFilter)
        noticeFinished(agents)
        crew = OrnamentCrew(agents, lingering: Set(lingering.keys))
        state.agents = crew.shown
        state.subAgents = crew.folded
        // A crowd gets a smaller size, so it doesn't take over the desktop.
        state.scale = crew.shown.count > 8 ? max(settings.ornamentScale - 1, 2) : settings.ornamentScale
        target = OrnamentLayout.compute(crew)
        if state.layout.islands.isEmpty || !animates { state.layout = target }
        announce(crew.shown)
        draw()
        updateTimer()
    }

    private var animates: Bool { model.animating && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A sub-agent whose turn just ended sends a lantern to whoever started it, and stays until it's there.
    private func noticeFinished(_ agents: [Agent]) {
        guard animates else {
            lingering = [:]
            return
        }
        let before = Dictionary(state.agents.map { ($0.address, $0.state) }, uniquingKeysWith: { first, _ in first })
        for agent in agents where before[agent.address] == .working && (agent.state == .done || agent.state == .idle) {
            guard let parent = crew.parents[agent.address], lingering[agent.address] == nil else { continue }
            lingering[agent.address] = Date().addingTimeInterval(4)
            send(.lantern, from: agent.address, to: parent)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in
                guard let self, !self.closed else { return }
                self.lingering = self.lingering.filter { $0.value > Date() }
                self.agentsChanged()
            }
        }
    }

    /// Something for `to` leaves `from`; agents counted on another's islet use that one.
    func send(_ kind: OrnamentEffect.Kind, from: String, to: String) {
        guard animates, settings.islandVisible, let from = crew.host(of: from), let to = crew.host(of: to), from != to,
              kind == .boat || crew.parents[from] == to else { return }
        effects.append(OrnamentEffect(kind: kind, from: from, to: to, start: Date()))
        updateTimer()
    }

    private func updateTimer() {
        guard !closed else { return }
        let busy = state.layout != target || !effects.isEmpty
        let interval: TimeInterval? = !animates ? nil : busy ? 1.0 / 15 : 0.25
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = interval.map { interval in
            Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.step() }
            }
        }
        if interval == nil {
            effects = []
            state.marks = []
            state.hops = [:]
            if state.layout != target {
                state.layout = target
                draw()
            }
        }
    }

    private func step() {
        let moving = state.layout != target
        if moving { state.layout = state.layout.eased(to: target, by: 0.25) }
        // The water only has four frames a second; what travels on it is drawn apart.
        if moving || tick != Self.waveTick { draw() }
        stepEffects()
        if moving, talking != nil { placeCard() }
        updateTimer()
    }

    private func stepEffects() {
        guard !effects.isEmpty || !state.marks.isEmpty || !state.hops.isEmpty || state.speaking != nil else { return }
        let now = Date()
        var marks: [OrnamentEffect.Mark] = []
        var hops: [String: Int] = [:]
        effects.removeAll { effect in
            guard let frame = effect.frame(at: now, in: state.layout, depth: depth) else { return true }
            marks += frame.marks
            if frame.hop > 0 { hops[effect.to] = frame.hop }
            return false
        }
        if let speaker = state.speaking.flatMap(crew.host), hops[speaker] == nil, tick.isMultiple(of: 2) { hops[speaker] = 1 }
        if state.marks != marks { state.marks = marks }
        if state.hops != hops { state.hops = hops }
    }

    /// Distance to the nearest sand, from the field the water was drawn with.
    private func depth(_ p: CGPoint) -> Float {
        guard let field else { return 99 }
        let x = Int(p.x + field.size.width / 2), y = Int(p.y + field.size.height)
        guard x >= 0, y >= 0, x < Int(field.size.width), y < Int(field.size.height) else { return 99 }
        return field.values[y * Int(field.size.width) + x]
    }

    private static var waveTick: Int { Int(Date().timeIntervalSinceReferenceDate * 4) }

    private func draw() {
        tick = Self.waveTick
        let a = state.layout.extent, b = target.extent
        let size = CGSize(width: max(a.width, b.width) * 2, height: max(a.height, b.height))
        let hour = SkyClock.shared.hour(at: Date())
        let palette = SkyPalette.at(hour: hour)
        let glows = state.agents.compactMap { agent -> OrnamentPainter.Glow? in
            guard agent.state.needsAttention, let at = state.layout.feet[agent.address] else { return nil }
            return .init(at: at, color: agent.state.isNeedsYou ? PixelPalette.waiting : PixelPalette.error)
        }
        let painter = OrnamentPainter(
            layout: state.layout, size: size, water: Self.rgb(palette.water), waterDeep: Self.rgb(palette.waterDeep),
            crest: Self.rgb(palette.crest), night: palette.stars, glows: glows, gray: !model.store.isLive,
            // The same waves at either timer speed.
            tick: tick
        )
        if field?.islands != state.layout.islands || field?.size != size {
            field = (state.layout.islands, size, painter.distances())
        }
        state.image = painter.image(field: field?.values ?? [])
        let resized = state.size != size
        state.size = size
        if resized || window.frame.width != size.width * CGFloat(state.scale) { resize() }
    }

    private static func rgb(_ color: Color) -> OrnamentPainter.RGB {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return (UInt8(c.redComponent * 255), UInt8(c.greenComponent * 255), UInt8(c.blueComponent * 255))
    }

    /// Grows and shrinks around the bottom center where the user put it, or in the corner of the main screen;
    /// never far off the screen (its faded edge may hang over).
    private func resize() {
        let scale = CGFloat(state.scale)
        let size = NSSize(width: state.size.width * scale, height: state.size.height * scale)
        let home = placed.flatMap { at in NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(CGPoint(x: at.x, y: at.y + 20 * scale)) } }
        let area = (home ?? NSScreen.screens.first ?? NSScreen.main!).visibleFrame
        var origin = CGPoint(x: area.maxX - size.width - 24, y: area.minY + 24)
        if home != nil, let placed {
            let over = 16 * scale
            origin.x = min(max(placed.x - size.width / 2, area.minX - over), area.maxX - size.width + over)
            origin.y = min(max(placed.y, area.minY - over), area.maxY - size.height + over)
        }
        window.setFrame(NSRect(x: origin.x.rounded(), y: origin.y.rounded(), width: size.width, height: size.height), display: true)
        placeCard()
    }

    // MARK: Showing

    private func applyVisibility() {
        guard !closed else { return }
        let needed = model.store.agents.contains { $0.state.needsAttention }
        let raised = settings.ornamentOnTop || needed || cardOpen
        let level = raised ? NSWindow.Level.floating : Self.restLevel
        let changed = window.level != level
        if changed { window.level = level }
        if settings.islandVisible {
            // Never key: raising it must not take the keyboard.
            if !window.isVisible || (changed && raised) { window.orderFrontRegardless() }
        } else {
            model.collapse()
            window.orderOut(nil)
            hover(at: nil)
            hideBubble()
        }
    }

    // MARK: Mouse

    private func agent(at point: CGPoint) -> Agent? {
        let scale = CGFloat(state.scale)
        let p = CGPoint(x: point.x / scale - state.size.width / 2, y: point.y / scale - state.size.height)
        return state.agents
            .filter { agent in
                guard let feet = state.layout.feet[agent.address] else { return false }
                return abs(p.x - feet.x) <= 9 && p.y >= feet.y - 18 && p.y <= feet.y + 2
            }
            // The one in front wins.
            .max { (state.layout.feet[$0.address]?.y ?? 0) < (state.layout.feet[$1.address]?.y ?? 0) }
    }

    /// The character's square on screen.
    private func screenRect(_ address: String) -> NSRect? {
        guard let host = crew.host(of: address), let feet = state.layout.feet[host] else { return nil }
        let scale = CGFloat(state.scale)
        return NSRect(x: window.frame.midX + (feet.x - 8) * scale, y: window.frame.minY - feet.y * scale, width: 16 * scale, height: 16 * scale)
    }

    private func click(at point: CGPoint) {
        hover(at: nil)
        hideBubble()
        if let agent = agent(at: point) {
            // With the computer on, it switches to that agent.
            if model.mode == .panel(agent.address) { model.collapse() } else { model.openPanel(agent.address) }
        } else if !state.full {
            model.toggleList()
        }
    }

    private func hover(at point: CGPoint?) {
        let agent = point.flatMap(agent(at:))
        guard state.hovered != agent?.address else { return }
        state.hovered = agent?.address
        hoverTask?.cancel()
        hoverPanel.orderOut(nil)
        guard let agent, !cardOpen else { return }
        if bubbleAgent == agent.address { hideBubble() }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.state.hovered == agent.address, let anchor = self.screenRect(agent.address) else { return }
            let store = self.model.store
            let host = NSHostingView(rootView: HoverCardView(agent: agent, store: store, now: Date())
                .padding(6)
                .background(PixelFrame(fill: OrnamentCard.sea))
                .environment(\.colorScheme, .dark))
            self.hoverPanel.contentView = host
            self.hoverPanel.setFrame(self.beside(anchor, size: host.fittingSize, above: true), display: true)
            self.hoverPanel.orderFrontRegardless()
        }
        hoverTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: task)
    }

    /// Moves with the pointer; near a screen edge it catches.
    private func drag(to origin: CGPoint) {
        var frame = window.frame
        frame.origin = origin
        if let area = (window.screen ?? NSScreen.main)?.visibleFrame {
            let catches: CGFloat = 18
            if abs(frame.minX - area.minX) < catches { frame.origin.x = area.minX }
            if abs(frame.maxX - area.maxX) < catches { frame.origin.x = area.maxX - frame.width }
            if abs(frame.minY - area.minY) < catches { frame.origin.y = area.minY }
            if abs(frame.maxY - area.maxY) < catches { frame.origin.y = area.maxY - frame.height }
        }
        window.setFrameOrigin(NSPoint(x: frame.minX.rounded(), y: frame.minY.rounded()))
        placed = CGPoint(x: window.frame.midX, y: window.frame.minY)
        hideBubble()
        placeCard()
    }

    private func savePosition() {
        settings.ornamentPosition = placed
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, on: Bool = false, tag: Int = 0, to menu: NSMenu) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            item.tag = tag
            menu.addItem(item)
        }
        add("Agent List", #selector(showList), to: menu)
        add("Launch Agent…", #selector(showLaunch), to: menu)
        add("Today", #selector(showToday), to: menu)
        menu.addItem(.separator())
        let sizes = NSMenu()
        for (title, scale) in [("Small", 2), ("Medium", 3), ("Large", 4)] {
            add(title, #selector(setScale(_:)), on: settings.ornamentScale == scale, tag: scale, to: sizes)
        }
        let size = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        size.submenu = sizes
        menu.addItem(size)
        add("Always on Top", #selector(toggleOnTop), on: settings.ornamentOnTop, to: menu)
        menu.addItem(.separator())
        add("Settings…", #selector(showSettings), to: menu)
        return menu
    }

    @objc private func showList() { model.showList() }
    @objc private func showLaunch() { model.openLaunch() }
    @objc private func showToday() { model.openToday() }
    @objc private func setScale(_ item: NSMenuItem) { settings.ornamentScale = item.tag }
    @objc private func toggleOnTop() { settings.ornamentOnTop.toggle() }
    @objc private func showSettings() { NotificationCenter.default.post(name: .atollShowSettings, object: nil) }

    // MARK: Bubble

    /// An agent that just started waiting or failed says so for a few seconds.
    private func announce(_ agents: [Agent]) {
        let now = Set(agents.filter { $0.state.needsAttention }.map(\.address))
        defer { waiting = now }
        if let shown = bubbleAgent, !now.contains(shown) { hideBubble() }
        guard settings.speechBubbles, settings.islandVisible, !cardOpen,
              let fresh = agents.first(where: { now.contains($0.address) && !waiting.contains($0.address) }) else { return }
        bubbleAgent = fresh.address
        bubbleTask?.cancel()
        // After it has walked to the front.
        let show = DispatchWorkItem { [weak self] in self?.showBubble(fresh.address) }
        bubbleTask = show
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: show)
    }

    private func showBubble(_ address: String) {
        guard bubbleAgent == address, !cardOpen, let agent = model.store.agent(address), let anchor = screenRect(address) else { return }
        func view(_ tailX: CGFloat) -> PixelBubble {
            PixelBubble(symbol: agent.state.symbol, title: agent.state.fullLabel, detail: agent.displayName,
                        color: agent.state.color, tailX: tailX) { [weak self] in
                self?.hideBubble()
                self?.model.openPanel(address)
            }
        }
        let size = NSHostingView(rootView: view(0)).fittingSize
        let area = window.screen?.visibleFrame ?? window.frame
        let x = min(max(anchor.midX - size.width / 2, area.minX + 8), area.maxX - size.width - 8).rounded()
        bubblePanel.contentView = FirstMouseHostingView(rootView: view(anchor.midX - x))
        bubblePanel.setFrame(NSRect(x: x, y: max(anchor.minY - size.height - 4, area.minY), width: size.width, height: size.height), display: true)
        bubblePanel.orderFrontRegardless()
        let hide = DispatchWorkItem { [weak self] in self?.hideBubble() }
        bubbleTask = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: hide)
    }

    private func hideBubble() {
        bubbleTask?.cancel()
        bubbleAgent = nil
        bubblePanel.orderOut(nil)
    }

    // MARK: Card

    /// Something is open at the atoll itself. (The computer stands apart: the atoll goes on as if nothing were open.)
    private var cardOpen: Bool { model.isExpanded && pane === card }

    /// The window that shows the open pane.
    private var pane: IslandPanel {
        if state.full, case .panel = model.mode { return computer }
        return card
    }

    private func applyCard() {
        guard !closed else { return }
        let mode = model.mode
        if case .panel = mode {} else if state.full { state.full = false }
        let front = mode == .collapsed ? nil : pane
        let hadKeyboard = card.isKeyWindow || computer.isKeyWindow
        if let front {
            hover(at: nil)
            hideBubble()
            if front === computer {
                if !computer.isVisible { placeComputer() }
            } else {
                placeCard()
            }
            front.acceptsKey = true
            if !front.isKeyWindow {
                if !hadKeyboard { previousApp = NSWorkspace.shared.frontmostApplication }
                front.makeKeyAndOrderFront(nil)
            }
            installMonitors()
        }
        for other in [card, computer] where other !== front {
            other.acceptsKey = false
            other.orderOut(nil)
        }
        if front == nil {
            removeMonitors()
            // We never activated: hand the keyboard back to the app that had it.
            if hadKeyboard { previousApp?.activate() }
        }
    }

    /// Where the user left it, else in the middle of the atoll's screen.
    private func placeComputer() {
        if let saved = settings.computerFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersection(saved).width > 120 && $0.visibleFrame.contains(CGPoint(x: $0.visibleFrame.midX, y: saved.maxY - 10)) }) {
            computer.setFrame(saved, display: true)
            return
        }
        let area = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let size = CGSize(width: min(RetroComputer.defaultSize.width, area.width - 40), height: min(RetroComputer.defaultSize.height, area.height - 40))
        computer.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height), display: true)
    }

    /// Who is talking in a speech bubble; nil while a card is open instead.
    private var talking: String? {
        guard !state.full, case .panel(let address) = model.mode, model.store.agent(address) != nil else { return nil }
        return address
    }

    private func placeCard() {
        guard model.isExpanded, pane === card else { return }
        if let talking {
            // Over the speaker's head, or under its feet when there's no room.
            let anchor = screenRect(talking) ?? window.frame.insetBy(dx: window.frame.width * 0.4, dy: window.frame.height * 0.4)
            let frame = beside(anchor, size: CGSize(width: TalkBubble.width, height: cardHeight), above: true, gap: -4)
            show(frame, tail: .init(edge: frame.midY > anchor.midY ? .bottom : .top, at: anchor.midX - frame.minX))
            return
        }
        // Beside the whole atoll (its faded edge may be covered).
        let anchor = window.frame.insetBy(dx: 12 * CGFloat(state.scale), dy: 0)
        let screenWidth = window.screen?.visibleFrame.width ?? 1200
        let frame = beside(anchor, size: CGSize(width: min(OrnamentCard.showsBoard(model) ? NoticeBoard.width : OrnamentCard.width, screenWidth - 16), height: cardHeight), above: false)
        show(frame, tail: .init(edge: frame.midX < anchor.midX ? .right : .left, at: frame.maxY - anchor.midY))
    }

    /// The open agent on the computer instead of in its speech bubble.
    func showTerminal() { state.full = true }

    private func show(_ frame: NSRect, tail: PixelFrame.Tail) {
        let changed = card.frame != frame || state.tail != tail
        if card.frame != frame { card.setFrame(frame, display: true) }
        if state.tail != tail { state.tail = tail }
        // The shadow follows the frame's outline.
        if changed { DispatchQueue.main.async { [weak self] in self?.card.invalidateShadow() } }
    }

    /// Above the anchor, or beside it on whichever side has room; always on the ornament's screen.
    private func beside(_ anchor: NSRect, size: CGSize, above: Bool, gap: CGFloat? = nil) -> NSRect {
        let area = (window.screen ?? NSScreen.main)?.visibleFrame.insetBy(dx: 8, dy: 8) ?? anchor
        let gap = gap ?? (above ? 10 : 2)
        var origin: CGPoint
        if above {
            origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
            if origin.y + size.height > area.maxY { origin.y = anchor.minY - gap - size.height }
        } else {
            let right = anchor.maxX + gap, left = anchor.minX - gap - size.width
            let fitsRight = right + size.width <= area.maxX
            origin = CGPoint(x: fitsRight || left < area.minX ? right : left, y: anchor.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, area.minX), max(area.maxX - size.width, area.minX))
        origin.y = min(max(origin.y, area.minY), max(area.maxY - size.height, area.minY))
        return NSRect(x: origin.x.rounded(), y: origin.y.rounded(), width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    private func installMonitors() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                nonisolated(unsafe) let unsafeEvent = event
                let handled = MainActor.assumeIsolated {
                    guard let self else { return false }
                    if self.handleTalkKey(unsafeEvent) { return true }
                    return KeyCommands(model: self.model, settings: self.settings).handle(unsafeEvent, in: self.pane)
                }
                return handled ? nil : event
            }
        }
        guard clickMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }) { clickMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            nonisolated(unsafe) let unsafeEvent = event
            MainActor.assumeIsolated {
                // The ornament handles its own clicks.
                guard let self, unsafeEvent.window !== self.card, unsafeEvent.window !== self.window else { return }
                self.clickedOutside()
            }
            return event
        }) { clickMonitors.append(local) }
    }

    /// Keys that mean something else here: esc ends the talk or closes the computer (⌘W too); in a talk ⌘Y / ⌘N
    /// answer, and ⌘F needs the computer.
    private func handleTalkKey(_ event: NSEvent) -> Bool {
        guard event.window === pane, case .panel(let address) = model.mode, !model.completionActive else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53, flags.isEmpty {
            // Leaves an input method's composition alone.
            if (pane.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            // An open search closes first.
            guard talking != nil || model.outputSearch == nil else { return false }
            model.collapse()
            return true
        }
        if state.full, flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            model.collapse()
            return true
        }
        guard talking != nil, flags == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "y", "n":
            guard let agent = model.store.agent(address), agent.permissionChoices != nil else { return false }
            let choice: ListAnswer = event.charactersIgnoringModifiers?.lowercased() == "y" ? .allow : .deny
            model.store.respond(choice, to: address, episode: agent.waitingSince)
            return true
        case "f":
            state.full = true
            DispatchQueue.main.async { [weak self] in self?.model.openSearch() }
            return true
        default:
            return false
        }
    }

    private func clickedOutside() {
        guard NSApp.modalWindow == nil, model.isExpanded, !model.pinned, !state.full else { return }
        model.collapse()
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors.removeAll()
    }
}

/// Takes every mouse event for the ornament, telling clicks from drags. (Fully transparent pixels never get here:
/// the window server passes those clicks to whatever is behind.)
final class OrnamentSurface: NSView {
    var onMove: ((CGPoint?) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onDragStart: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    var onMenu: (() -> NSMenu?)?
    /// Pointer (screen) and window origin when the button went down.
    private var pressed: (mouse: CGPoint, origin: CGPoint)?
    private var dragging = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onMove?(nil) }

    override func mouseDown(with event: NSEvent) {
        pressed = (NSEvent.mouseLocation, window?.frame.origin ?? .zero)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - pressed.mouse.x, dy = now.y - pressed.mouse.y
        if !dragging {
            guard hypot(dx, dy) > 4 else { return }
            dragging = true
            onDragStart?()
        }
        onDrag?(CGPoint(x: pressed.origin.x + dx, y: pressed.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { onDragEnd?() } else if pressed != nil { onClick?(convert(event.locationInWindow, from: nil)) }
        pressed = nil
        dragging = false
    }

    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
}

/// The scene with its characters standing on it.
struct OrnamentView: View {
    let state: OrnamentState
    let model: IslandModel

    var body: some View {
        let scale = CGFloat(state.scale)
        ZStack(alignment: .topLeading) {
            if let image = state.image {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: state.size.width * scale, height: state.size.height * scale)
            }
            OrnamentTraffic(state: state)
            ForEach(state.agents) { agent in
                if let feet = state.layout.feet[agent.address] {
                    AgentSprite(agent: agent, store: model.store, scale: state.scale)
                        .overlay(alignment: .topTrailing) {
                            let resting = state.subAgents[agent.address]?.count ?? 0
                            if resting > 0 {
                                Text("+\(resting)")
                                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(PixelInk.outline)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(PaneBox().fill(PixelInk.cream))
                                    .overlay(PaneBox().strokeBorder(PixelInk.outline, lineWidth: 1))
                                    .fixedSize()
                                    .offset(x: 12, y: -4)
                                    .accessibilityLabel("\(resting) sub-agent\(resting == 1 ? "" : "s") at rest")
                            }
                        }
                        .brightness(state.hovered == agent.address ? 0.12 : 0)
                        .offset(x: (feet.x + state.size.width / 2 - 8).rounded() * scale,
                                y: (feet.y + state.size.height - 15).rounded() * scale - (state.hovered == agent.address ? scale : 0) - CGFloat(state.hops[agent.address] ?? 0) * scale)
                        .zIndex(1000 + feet.y) // feet.y is negative; the water is at 0
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.islandAnimating, model.animating)
    }
}

/// Boats and lanterns, on their own so the characters aren't laid out again for each of their frames.
private struct OrnamentTraffic: View {
    let state: OrnamentState

    var body: some View {
        let scale = CGFloat(state.scale)
        Canvas { context, _ in
            for mark in state.marks {
                let rect = CGRect(x: (CGFloat(mark.x) + state.size.width / 2) * scale, y: (CGFloat(mark.y) + state.size.height) * scale,
                                  width: CGFloat(mark.width) * scale, height: CGFloat(mark.height) * scale)
                context.fill(Path(rect), with: .color(mark.color.color.opacity(mark.opacity)))
            }
        }
        .frame(width: state.size.width * scale, height: state.size.height * scale)
        .zIndex(1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The pane opened from the ornament: the character's speech bubble, the notice board, or the launch form or Today in a sand frame.
struct OrnamentCard: View {
    let model: IslandModel
    let state: OrnamentState
    let onHeight: (CGFloat) -> Void

    /// Deep water: dark enough for the terminal's colors.
    static let sea = PixelColor(0x142C3C).color
    /// Frame and tail around the content, on each side.
    private static let side = PixelFrame.tailLength + PixelFrame.unit * 3

    static let width = IslandModel.expandedWidth + side * 2

    /// The list; also for a panel whose agent is gone.
    static func showsBoard(_ model: IslandModel) -> Bool {
        if case .panel(let address) = model.mode { return model.store.agent(address) == nil }
        return model.mode == .list
    }

    var body: some View {
        if !state.full, case .panel(let address) = model.mode, let agent = model.store.agent(address) {
            TalkBubble(model: model, state: state, agent: agent)
                .id(address)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
                .frame(maxHeight: .infinity, alignment: state.tail?.edge == .bottom ? .bottom : .top)
                .environment(\.islandAnimating, model.animating)
        } else if Self.showsBoard(model) {
            NoticeBoard(model: model)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
                .frame(maxHeight: .infinity, alignment: .top)
                .environment(\.islandAnimating, model.animating)
        } else if !state.full {
            pane
        }
    }

    private var pane: some View {
        content
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .buttonStyle(PixelButtonStyle())
            .menuStyle(.button)
            .tint(PixelInk.sand)
            .padding(.horizontal, Self.side)
            .padding(.vertical, PixelFrame.unit * 3)
            .background(PixelFrame(
                fill: Self.sea, tail: state.tail,
                room: EdgeInsets(top: 0, leading: PixelFrame.tailLength, bottom: 0, trailing: PixelFrame.tailLength)
            ))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            .environment(\.islandAnimating, model.animating)
    }

    @ViewBuilder
    private var content: some View {
        switch model.mode {
        case .collapsed, .list, .panel:
            EmptyView()
        case .launch:
            LaunchFormView(model: model)
        case .today:
            TodayView(model: model)
        }
    }
}
