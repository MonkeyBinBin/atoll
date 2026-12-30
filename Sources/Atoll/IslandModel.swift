import AppKit
import AtollCore
import Observation

/// Where the island sits on its screen.
struct ScreenGeometry: Equatable {
    var screenFrame: CGRect
    var hasNotch: Bool
    /// Notch rect in screen coordinates (zero width without a notch).
    var notchMinX: CGFloat
    var notchWidth: CGFloat
    /// Height of the top band (notch or menu bar).
    var barHeight: CGFloat
    /// Room on each side of the notch.
    var leftRoom: CGFloat
    var rightRoom: CGFloat

    static func of(_ screen: NSScreen) -> ScreenGeometry {
        of(
            frame: screen.frame, visibleFrame: screen.visibleFrame, safeAreaTop: screen.safeAreaInsets.top,
            leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea
        )
    }

    /// `NSScreen`'s values: `leftArea`/`rightArea` are the menu bar areas beside the notch (nil without one).
    static func of(
        frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat, leftArea: CGRect?, rightArea: CGRect?
    ) -> ScreenGeometry {
        let menuBar = max(frame.maxY - visibleFrame.maxY, 24)
        if safeAreaTop > 0, let left = leftArea, let right = rightArea {
            // Derived from widths only, independent of which coordinate space the rects use.
            let notchMinX = frame.minX + left.width
            let notchWidth = frame.width - left.width - right.width
            return ScreenGeometry(
                screenFrame: frame, hasNotch: true, notchMinX: notchMinX, notchWidth: notchWidth,
                barHeight: safeAreaTop, leftRoom: left.width, rightRoom: right.width
            )
        }
        return ScreenGeometry(
            screenFrame: frame, hasNotch: false, notchMinX: frame.midX, notchWidth: 0,
            barHeight: min(menuBar, 30), leftRoom: frame.width / 2, rightRoom: frame.width / 2
        )
    }

    /// The island window's frame: collapsed, the left wing ends at the notch (centered without one); expanded
    /// (`width`, and `contentHeight` below the row), centered on the notch or screen. Kept on screen, rounded.
    func islandFrame(layout: IslandLayout, expanded: (width: CGFloat, contentHeight: CGFloat)?) -> CGRect {
        var width = layout.collapsedWidth
        var height = layout.height
        let centerX = hasNotch ? notchMinX + notchWidth / 2 : screenFrame.midX
        var x: CGFloat
        if let expanded {
            width = expanded.width
            height = layout.height + expanded.contentHeight
            x = centerX - width / 2
        } else if hasNotch {
            x = notchMinX - layout.leftWidth
        } else {
            x = centerX - width / 2
        }
        let topInset: CGFloat = hasNotch ? 0 : 2
        let y = screenFrame.maxY - topInset - height
        x = min(max(x, screenFrame.minX), screenFrame.maxX - width)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.up), height: height.rounded(.up))
    }
}

/// Collapsed-row layout: widths computed explicitly so the window can hug the island.
struct IslandLayout: Equatable {
    var pinned: [Agent]
    var others: [Agent]
    var hint: String?
    var leftWidth: CGFloat
    var rightWidth: CGFloat
    var centerWidth: CGFloat
    var height: CGFloat
    var rightScrolls: Bool
    /// Extra inset at the outer ends of a floating capsule so content clears its rounding.
    var endInset: CGFloat = 0
    /// "atoll +3": the island is filtered to a space (ticket 42), with how many agents it hides.
    var spaceLabel: String?
    /// Sub-agents folded into a shown character, by its address (`SubAgents.fold`); counted on a badge on it.
    var subAgents: [String: [Agent]] = [:]

    static let slot: CGFloat = 22
    /// Always-visible buttons (launch, today, list) at the outer end of the right wing.
    static let buttonWidth: CGFloat = 20
    static let buttonsWidth: CGFloat = buttonWidth * 3
    static let padding: CGFloat = 10
    nonisolated(unsafe) static let hintFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    nonisolated(unsafe) static let spaceFont = NSFont.systemFont(ofSize: 10, weight: .medium)

    var collapsedWidth: CGFloat { leftWidth + centerWidth + rightWidth }

    static func compute(agents: [Agent], geometry: ScreenGeometry, offlineText: String?, spaceLabel: String? = nil) -> IslandLayout {
        let (shown, folded) = SubAgents.fold(agents)
        let pinned = shown.filter { $0.state.needsAttention }
        let others = shown.filter { !$0.state.needsAttention }
        var hint: String?
        if let offlineText {
            hint = offlineText
        } else if let first = pinned.first {
            let verb = first.state.isNeedsYou ? "needs you" : "has an error"
            hint = "\(first.displayName) \(verb)" + (pinned.count > 1 ? " +\(pinned.count - 1)" : "")
        }
        let hintWidth = hint.map { ceil(($0 as NSString).size(withAttributes: [.font: hintFont]).width) + 8 } ?? 0
        let maxSide = geometry.hasNotch ? min(geometry.leftRoom, geometry.rightRoom) - 40 : 360
        var left = pinned.isEmpty && hint == nil ? 0 : padding * 2 + CGFloat(pinned.count) * slot + hintWidth
        left = min(left, maxSide)
        let othersWidth = CGFloat(others.count) * slot + padding * 2
        let rightMax = min(maxSide, 8 * slot + padding * 2)
        var right = others.isEmpty ? 0 : min(othersWidth, rightMax)
        if let spaceLabel {
            // The filtered space's name sits in front of its characters, even when none are left to show.
            let labelWidth = min(ceil((spaceLabel as NSString).size(withAttributes: [.font: spaceFont]).width) + 4, 110)
            right = (others.isEmpty ? padding * 2 : right) + labelWidth
        } else if agents.isEmpty, offlineText == nil {
            // Minimal capsule with the empty-island icon.
            right = slot + padding * 2
            left = geometry.hasNotch ? padding : 0
        }
        if geometry.hasNotch {
            left = max(left, padding)
            right = max(right, padding)
        }
        right += buttonsWidth
        let center: CGFloat = geometry.hasNotch ? geometry.notchWidth : (left > 0 && right > 0 ? 6 : 0)
        let height = geometry.hasNotch ? geometry.barHeight : max(geometry.barHeight - 4, 22)
        let endInset = geometry.hasNotch ? 0 : max(height / 2 - padding, 0)
        if left > 0 { left += endInset }
        if right > 0 { right += endInset }
        return IslandLayout(
            pinned: pinned, others: others, hint: hint,
            leftWidth: left, rightWidth: right, centerWidth: center,
            height: height,
            rightScrolls: othersWidth > rightMax,
            endInset: endInset,
            spaceLabel: spaceLabel,
            subAgents: folded
        )
    }
}

/// UI navigation state, shared by the island (collapsed row, list, panel or launch form) and the window, where
/// the list is always shown and `mode` says what is beside it (`.list` = nothing; never `.collapsed`).
@MainActor
@Observable
final class IslandModel {
    enum Mode: Equatable {
        case collapsed
        case list
        case panel(String)
        case launch
        /// Today's finished turns (ticket 38).
        case today
    }

    let store: AgentStore
    let settings: AppSettings
    /// Finds installed agent CLIs for the launch form; the app replaces it with one that saves its results.
    var agentCLIDetector = AgentCLIDetector()
    /// The catalog with the CLIs added in Settings; kept rather than computed (the panel reads it on every
    /// render), and updated by the app when Settings changes.
    var agentCLIs: [AgentCLI]
    var mode: Mode = .collapsed {
        didSet {
            guard mode != oldValue else { return }
            // A pin lasts for one expansion: the next one closes on outside clicks again.
            if mode == .collapsed { pinned = false }
            hover = nil
            allClear = false
            // Leaving a panel (by any route) drops its output: it lives only while the panel is open.
            if case .panel = oldValue {
                if case .panel = mode {} else { store.closePanel() }
                // The find query belongs to that agent's panel only.
                resetSearch()
            }
            onModeChange?(mode)
        }
    }
    /// The selected list row, by agent: the list reorders on its own, and ⌘Y / ⌘N must never answer whoever
    /// moved into the row. An agent that leaves the list leaves nothing selected until the user picks again.
    private(set) var selectedAddress: String?
    /// Where the selection was last put, to start from when the list opens or the selected agent is gone.
    @ObservationIgnored private var lastSelectedIndex = 0

    /// The selected agent's current row.
    var selection: Int? {
        guard let selectedAddress else { return nil }
        return listAgents.firstIndex { $0.address == selectedAddress }
    }

    private func select(index: Int) {
        let agents = listAgents
        lastSelectedIndex = min(max(index, 0), max(agents.count - 1, 0))
        selectedAddress = agents.indices.contains(lastSelectedIndex) ? agents[lastSelectedIndex].address : nil
    }
    /// Expanded and pinned: clicks outside the island (other apps, our other windows) leave it open.
    /// Esc, the header and the hotkeys still close it.
    var pinned = false

    /// A character under the mouse in the collapsed island; anchor is in window coordinates (top-left origin).
    struct Hover: Equatable {
        var address: String
        var anchor: CGRect
    }

    var hover: Hover?
    /// Where each character currently sits in the island window (top-left origin); anchors speech bubbles.
    var characterAnchors: [String: CGRect] = [:]
    var geometry: ScreenGeometry?
    /// Measured height of the expanded content (below the top row).
    var expandedContentHeight: CGFloat = 0
    @ObservationIgnored var onModeChange: ((Mode) -> Void)?
    /// The island's screen is showing a full-screen app.
    var fullScreen = false

    /// What the collapsed island shows given full screen; nil = hidden.
    var collapsedAgents: [Agent]? {
        let shown = SpaceGrouping.islandAgents(store.agents, filter: spaceFilter)
        return FullScreenPresence.collapsedAgents(shown, fullScreen: fullScreen, mode: settings.fullScreenMode)
    }

    // MARK: Spaces (ticket 42)

    /// The island's space filter as it applies now: one Herdr no longer has falls back to all.
    var spaceFilter: SpaceFilter {
        SpaceGrouping.effective(SpaceFilter(stored: settings.islandSpace), spaces: store.spaces)
    }

    func setSpaceFilter(_ filter: SpaceFilter) {
        settings.islandSpace = filter.stored
        if windowed, selection == nil { select(index: 0) }
    }

    var spaceChoices: [(SpaceFilter, String)] {
        SpaceGrouping.choices(agents: store.agents, spaces: store.spaces, selected: spaceFilter)
    }

    /// Tab / ⇧Tab in the list: the next / previous island filter.
    func cycleSpaceFilter(_ delta: Int) {
        let choices = spaceChoices.map(\.0)
        guard choices.count > 1 else { return }
        let current = choices.firstIndex(of: spaceFilter) ?? 0
        setSpaceFilter(choices[(current + delta + choices.count) % choices.count])
    }

    /// "atoll +3" in the collapsed island while it's filtered; nil showing everyone.
    var spaceLabel: String? {
        let filter = spaceFilter
        guard filter != .all else { return nil }
        let name = spaceChoices.first { $0.0 == filter }?.1 ?? SpaceGrouping.otherName
        let hidden = store.agents.count - SpaceGrouping.islandAgents(store.agents, filter: filter).count
        return hidden > 0 ? "\(name) +\(hidden)" : name
    }

    /// The list's order (by space when there are spaces); selection and ⌘1–9 index into it.
    var listAgents: [Agent] { SpaceGrouping.listOrder(listedAgents) }

    /// Everyone in the island's list, where the space filter only narrows the collapsed row; the window has no
    /// such row, so there it narrows the list.
    var listedAgents: [Agent] {
        windowed ? SpaceGrouping.islandAgents(store.agents, filter: spaceFilter) : store.agents
    }

    /// The list row to highlight: beside an open panel in the window, that agent even after the list reorders.
    func isSelected(_ agent: Agent) -> Bool {
        if windowed, case .panel(let address) = mode { return agent.address == address }
        return agent.address == selectedAddress
    }

    /// Collapsed and nothing to show in full screen: the island steps aside (hotkeys still expand it).
    var hiddenByFullScreen: Bool { mode == .collapsed && collapsedAgents == nil }

    /// Nobody can see the island: displays asleep, screen locked, or another user's session is active.
    var screenAway = false

    /// Animations play only when enabled and the island is on screen; otherwise every view shows its
    /// still frame, so idle ticks stop costing CPU.
    var animating: Bool {
        settings.animationsEnabled && settings.islandVisible && !screenAway
            && (onIsland ? !hiddenByFullScreen : windowOnScreen)
    }

    /// Window and ornament style: some of it can be seen (not minimized, hidden or fully covered).
    var windowOnScreen = true

    /// The panes are in the desktop window instead of the island.
    var windowed: Bool { settings.displayStyle == .window }

    /// The island itself is showing. (The ornament's panes open and collapse like the island's, on a card.)
    var onIsland: Bool { settings.displayStyle == .island }

    /// `settings.displayStyle` just changed: start over from the new style's resting state.
    func displayStyleChanged() {
        store.closePanel()
        mode = restingMode
        select(index: lastSelectedIndex)
    }

    private var restingMode: Mode { windowed ? .list : .collapsed }

    func showsInCollapsedIsland(_ address: String) -> Bool {
        collapsedAgents?.contains { $0.address == address } ?? false
    }

    /// ⌘⇧1–5 in a panel: which quick reply to send. The panel performs it so it shares the reply
    /// box's send path (and its Resend memory); the token makes repeats of the same index distinct.
    struct QuickReplyRequest: Equatable {
        var index: Int
        var token: Int
    }

    private(set) var quickReplyRequest: QuickReplyRequest?

    func requestQuickReply(_ index: Int) {
        guard case .panel = mode, settings.quickReplies.indices.contains(index) else { return }
        quickReplyRequest = QuickReplyRequest(index: index, token: (quickReplyRequest?.token ?? 0) + 1)
    }

    /// ⌥↩ in the panel: queue the reply box's text. Seen by the key monitor, because the multi-line
    /// field editor would insert a newline instead of letting the button's shortcut fire.
    private(set) var queueRequest = 0

    func requestQueue() {
        guard case .panel = mode else { return }
        queueRequest += 1
    }

    /// Keys the focused text box's command suggestions take while shown. The key monitor sees them
    /// before the field editor (which would eat ↑↓ and Return); the box performs them.
    enum CompletionKey: Equatable {
        case previous, next, complete, accept, dismiss
    }

    struct CompletionKeyRequest: Equatable {
        var key: CompletionKey
        var token: Int
    }

    /// Set by the focused reply/task box while it shows suggestions.
    var completionActive = false
    private(set) var completionKeyRequest: CompletionKeyRequest?

    func requestCompletionKey(_ key: CompletionKey) {
        completionKeyRequest = CompletionKeyRequest(key: key, token: (completionKeyRequest?.token ?? 0) + 1)
    }

    /// ⌘F: find in the panel's terminal output; nil while the search row is closed.
    var outputSearch: OutputSearch?
    /// The search box has the keyboard: the key monitor turns ↩ / ⇧↩ into next / previous.
    var searchFieldFocused = false
    /// Bumped to move the keyboard into the search box (⌘F) or back to the reply box (Esc).
    private(set) var searchFocusRequest = 0
    private(set) var replyFocusRequest = 0
    /// Bumped when the user moves the search (typing, next / previous): the output scrolls to the current
    /// match then. A refresh alone doesn't, so scrolling away by hand sticks.
    private(set) var searchScrollRequest = 0

    /// A panel showing terminal output (the changes view hides the search row).
    var canSearch: Bool {
        guard case .panel = mode else { return false }
        return store.panel?.changes == nil
    }

    func openSearch() {
        guard canSearch else { return }
        if outputSearch == nil { outputSearch = OutputSearch() }
        searchFocusRequest += 1
    }

    func closeSearch() {
        resetSearch()
        replyFocusRequest += 1
    }

    private func resetSearch() {
        outputSearch = nil
        searchFieldFocused = false
    }

    func setSearchQuery(_ query: String) {
        guard outputSearch != nil, query != outputSearch?.query else { return }
        outputSearch?.setQuery(query)
        searchScrollRequest += 1
    }

    func stepSearch(forward: Bool) {
        guard outputSearch != nil else { return }
        outputSearch?.step(forward: forward)
        searchScrollRequest += 1
    }

    /// The open panel's reply box holds unsent text: auto-advance must not yank it away.
    var panelHasDraft = false
    /// Text to put in an agent's reply box when its panel opens (a reply from a notification that wasn't sent).
    var draftPrefill: [String: String] = [:]
    /// Briefly true after the last waiting agent was answered.
    private(set) var allClear = false
    @ObservationIgnored private var allClearTask: Task<Void, Never>?

    static let expandedWidth: CGFloat = 480
    static let largePanelWidth: CGFloat = 960

    /// Width of the expanded island: wider for a panel in large mode.
    func expandedWidth(_ layout: IslandLayout) -> CGFloat {
        var base = Self.expandedWidth
        if case .panel = mode, settings.largePanel { base = Self.largePanelWidth }
        if let geometry { base = min(base, geometry.screenFrame.width - 16) }
        return max(base, layout.centerWidth + 2 * max(layout.leftWidth, layout.rightWidth))
    }

    init(store: AgentStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        agentCLIs = AgentCLI.merged(custom: settings.customAgentCLIs)
        mode = restingMode
    }

    var isExpanded: Bool { mode != .collapsed }

    var offlineText: String? {
        guard !store.isLive else { return nil }
        if store.compatibilityWarning != nil, store.connection == .offline { return "herdr-core incompatible · see Settings" }
        if store.connection == .connecting && store.lastUpdate == nil { return "Connecting to Herdr…" }
        let last = store.lastUpdate.map { Format.clock.string(from: $0) } ?? "never"
        return "Herdr offline · Last updated \(last)"
    }

    var layout: IslandLayout {
        let geometry = geometry ?? ScreenGeometry(
            screenFrame: .zero, hasNotch: false, notchMinX: 0, notchWidth: 0, barHeight: 28, leftRoom: 400, rightRoom: 400
        )
        let agents = mode == .collapsed ? collapsedAgents ?? [] : store.agents
        return IslandLayout.compute(
            agents: agents, geometry: geometry, offlineText: offlineText,
            spaceLabel: mode == .collapsed && collapsedAgents != nil ? spaceLabel : nil
        )
    }

    // MARK: Intents

    func toggleList() {
        mode = mode == .collapsed ? .list : restingMode
        select(index: lastSelectedIndex)
    }

    func showList() {
        mode = .list
        select(index: lastSelectedIndex)
    }

    func openPanel(_ address: String) {
        if let index = listAgents.firstIndex(where: { $0.address == address }) { select(index: index) }
        mode = .panel(address)
        store.openPanel(address)
    }

    func openToday() {
        store.closePanel()
        mode = .today
    }

    func openLaunch(prefill: LaunchPrefill? = nil) {
        store.closePanel()
        store.resetLaunch()
        launchPrefill = prefill
        mode = .launch
    }

    /// "Launch in new worktree" from a shared-tree warning: same project and tool, worktree on.
    func openLaunchInWorktree(for agent: Agent) {
        let toolID: String? = switch agent.tool {
        case .claudeCode: "builtin:claude"
        case .codex: "builtin:codex"
        case .generic: agent.app.flatMap { AgentCLI.matching(app: $0, in: agentCLIs) }.map(LaunchOption.detectedID)
        }
        openLaunch(prefill: LaunchPrefill(folder: agent.projectPath, optionID: toolID, worktree: true, space: agent.spaceID))
    }

    /// Values the launch form starts with once (taken when it appears).
    struct LaunchPrefill: Equatable {
        var folder: String
        var optionID: String?
        var worktree: Bool
        /// The Herdr space of the agent it came from (ticket 43).
        var space: String?
    }

    var launchPrefill: LaunchPrefill?
    /// What the form just sent; recorded as a recent launch once the store says it went out.
    var pendingLaunchRecipe: LaunchRecipe?

    /// Back to the collapsed island, or to the list alone in the window.
    func collapse() {
        store.closePanel()
        mode = restingMode
    }

    /// Esc: panel / Today → list → collapsed (launch form → collapsed).
    func escape() {
        switch mode {
        case .panel:
            // An open search row closes first and hands the keyboard back to the reply box.
            if outputSearch != nil, canSearch {
                closeSearch()
                return
            }
            store.closePanel()
            mode = .list
        case .today:
            mode = .list
            if selection == nil { select(index: lastSelectedIndex) }
        case .list, .launch:
            collapse()
        case .collapsed:
            break
        }
    }

    func moveSelection(_ delta: Int) {
        // The selected agent is gone: the first press picks the row it was in.
        select(index: selection.map { $0 + delta } ?? lastSelectedIndex)
    }

    func openSelected() {
        guard selection != nil, let selectedAddress else { return }
        openPanel(selectedAddress)
    }

    /// ⌘Y / ⌘N on the selected row: answer its permission dialog without opening the panel.
    func respondToSelected(_ choice: ListAnswer) {
        guard mode == .list, let agent = listAgents.first(where: { $0.address == selectedAddress }),
              agent.permissionChoices != nil else { return }
        store.respond(choice, to: agent.address, episode: agent.waitingSince)
    }

    /// ⌘1–⌘9
    func jump(to number: Int) {
        let index = number - 1
        let agents = listAgents
        guard agents.indices.contains(index) else { return }
        openPanel(agents[index].address)
    }

    /// Store: the answered agent settled; open the next waiting one unless the user is mid-typing.
    func autoAdvance(to next: String) {
        guard case .panel = mode, !panelHasDraft else { return }
        openPanel(next)
    }

    /// ⌘]: the earliest waiting agent other than the open one.
    func openNextWaiting() {
        guard case .panel(let current) = mode, let next = store.nextWaitingAgent(excluding: current) else { return }
        openPanel(next.address)
    }

    func showAllClear() {
        guard case .panel = mode else { return }
        allClear = true
        allClearTask?.cancel()
        allClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.allClear = false
        }
    }

    /// Second global shortcut: the agent that started waiting first. No-op when nobody waits.
    func openEarliestWaiting() {
        guard let agent = store.earliestWaitingAgent else { return }
        openPanel(agent.address)
    }

    /// Keep the panel valid if its agent disappears.
    func validate() {
        if case .panel(let address) = mode, store.agent(address) == nil {
            store.closePanel()
            mode = .list
        }
    }
}
