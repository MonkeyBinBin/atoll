import AppKit
import AtollCore
import SwiftUI

struct SettingsView: View {
    let store: AgentStore
    @Bindable var settings: AppSettings
    @State private var screens: [(id: UInt32, name: String)] = []
    @State private var monoFamilies: [String] = []
    /// Rows as typed (blanks allowed while editing); saved normalized. Stable ids keep
    /// text-field bindings valid while rows are removed or reordered.
    struct ReplyRow: Identifiable, Equatable {
        let id = UUID()
        var text: String
    }

    @State private var replyRows: [ReplyRow] = []
    @State private var launchSpaces: [HerdrSpace] = []
    /// The agent CLI being added (`index` nil) or edited in the sheet.
    struct CLIEdit: Identifiable {
        let id = UUID()
        var index: Int?
        var draft: AgentCLIDraft
    }

    @State private var cliEdit: CLIEdit?

    var body: some View {
        Form {
            Section("Sources") {
                ForEach(store.sources) { source in
                    let status = store.sourceStatus[source] ?? SourceStatus()
                    LabeledContent(source.name) {
                        HStack(spacing: 6) {
                            if let version = status.version {
                                Text(version).foregroundStyle(.secondary)
                            }
                            Circle().fill(Self.color(status)).frame(width: 8, height: 8)
                            Text(Self.text(status))
                        }
                    }
                    if let warning = status.compatibilityWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
                LabeledContent("Herdr app", value: store.herdrAppRunning ? "Running" : "Herdr app isn't running")
                Button("Reconnect") { store.reconnect() }
                Text("A source that isn't running (for example cmux closed) only affects its own agents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let floating = settings.displayStyle == .ornament
            Section("Display") {
                Picker("Show Atoll as", selection: $settings.displayStyle) {
                    Text("Island").tag(DisplayStyle.island)
                    Text("Floating atoll").tag(DisplayStyle.ornament)
                }
                .pickerStyle(.segmented)
                Text(floating
                     ? "An atoll on the desktop, one islet per agent. It comes to the front when an agent needs you. Drag to move it, right-click for its menu."
                     : "The dynamic island at the top of the screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(floating ? "Floating atoll" : "Island") {
                Toggle(floating ? "Show atoll" : "Show island", isOn: $settings.islandVisible)
                if floating {
                    Picker("Size", selection: $settings.ornamentScale) {
                        Text("Small").tag(2)
                        Text("Medium").tag(3)
                        Text("Large").tag(4)
                    }
                    Toggle("Always on top", isOn: $settings.ornamentOnTop)
                } else {
                    Picker("Screen", selection: $settings.displayID) {
                        Text("Automatic (built-in display)").tag(UInt32(0))
                        Text("Follow mouse").tag(AppSettings.followMouseDisplay)
                        ForEach(screens, id: \.id) { screen in
                            Text(screen.name).tag(screen.id)
                        }
                    }
                    Picker("In full screen", selection: $settings.fullScreenMode) {
                        Text("Show all").tag(FullScreenMode.showAll)
                        Text("Attention only").tag(FullScreenMode.attentionOnly)
                        Text("Hide").tag(FullScreenMode.hide)
                    }
                    Toggle("Decorations", isOn: $settings.decorations)
                }
                Toggle("Speech bubbles", isOn: $settings.speechBubbles)
                Toggle("Animations", isOn: $settings.animationsEnabled)
                Toggle("Auto-advance to next waiting agent", isOn: $settings.autoAdvance)
                Toggle("Change summary when a turn finishes (git)", isOn: $settings.changeSummary)
                Toggle("Warn when agents share a working tree (git)", isOn: $settings.sharedTreeWarning)
                Toggle("Today timeline (in memory, cleared at midnight)", isOn: $settings.todayTimeline)
                Toggle("Show terminals without status", isOn: $settings.showUnreportedTerminals)
            }

            Section("Launch presets") {
                if settings.launchPresets.isEmpty {
                    Text("Save one from the launch form: Presets → Save as preset…")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(settings.launchPresets.enumerated()), id: \.element.id) { index, preset in
                    PresetRow(preset: preset, isFirst: index == 0, isLast: index == settings.launchPresets.count - 1)
                }
                HStack {
                    Button("Clear recent launches") { settings.clearRecentLaunches() }
                        .disabled(settings.recentLaunches.isEmpty)
                    Spacer()
                    Text("\(settings.recentLaunches.count) recent")
                        .foregroundStyle(.secondary)
                }
                Text("Recent launches and presets, tasks included, are stored on this Mac (UserDefaults) only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Pinned folders") {
                if settings.pinnedFolders.isEmpty {
                    Text("Pin a recent folder to keep it at the top of the Folder menu.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(settings.pinnedFolders.enumerated()), id: \.element) { index, path in
                    FolderRow(path: path, pinned: true, isFirst: index == 0, isLast: index == settings.pinnedFolders.count - 1)
                }
            }

            Section("Recent folders") {
                let recent = settings.folders.unpinnedRecent
                if recent.isEmpty {
                    Text("Folders you launch in show up here and in the launch form's Folder menu.")
                        .foregroundStyle(.secondary)
                }
                ForEach(recent, id: \.self) { path in
                    FolderRow(path: path, pinned: false)
                }
                HStack {
                    Button("Add folder…", action: addFolder)
                    Button("Clear") { settings.clearRecentFolders() }
                        .disabled(recent.isEmpty)
                    Spacer()
                    Text("Keeps the last \(FolderList.limit); launching moves a folder to the top.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("No output") {
                Picker("Mark no output after", selection: $settings.noOutputMinutes) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 20], id: \.self) { Text("\($0) min").tag($0) }
                }
                Text("A Working agent whose screen hasn't changed this long shows \"No output for …\". Each screen is read every \(Int(store.timing.outputCheckInterval / 60)) minutes and only a hash of it is kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Output") {
                Picker("Font", selection: $settings.outputFontFamily) {
                    Text("Automatic (\(TerminalFont.resolvedName(family: "")))").tag("")
                    ForEach(monoFamilies, id: \.self) { Text($0).tag($0) }
                }
                Stepper(value: $settings.outputFontSize, in: AppSettings.fontSizeRange, step: 1) {
                    LabeledContent("Size", value: "\(Int(settings.outputFontSize)) pt")
                }
                if settings.displayStyle == .island { Toggle("Large panel", isOn: $settings.largePanel) }
                Toggle("Messages only (Claude Code, Codex)", isOn: $settings.messagesOnly)
                Text("Nerd Font icons need a Nerd Font installed; Automatic picks one when available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Notifications") {
                Toggle("Notifications", isOn: $settings.notificationsEnabled)
                Toggle("Show waiting reason in notifications", isOn: $settings.notifyShowsWaitingReason)
                Text("Puts the command or question (e.g. \"Bash: rm -rf dist\") in the notification. Only then can you Allow from it; Deny and Reply work either way.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Only notify for the island's space", isOn: $settings.notifyIslandSpaceOnly)
                Text("When the island shows one Herdr space, agents elsewhere don't notify (they still show on the island). The panel's \"notify when done\" bell always notifies.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Remind after", selection: $settings.reminderMinutes) {
                    Text("Off").tag(0)
                    ForEach([2, 5, 10], id: \.self) { Text("\($0) min").tag($0) }
                }
                Text("An agent still waiting this long notifies and bubbles once more.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Needs you and Error always notify. Turn on Done per agent or project:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(store.agents) { agent in
                    Toggle(agent.displayName, isOn: Binding(
                        get: { settings.doneNotifyAgents.contains(agent.address) },
                        set: { on in
                            if on { settings.doneNotifyAgents.insert(agent.address) } else { settings.doneNotifyAgents.remove(agent.address) }
                        }
                    ))
                }
                ForEach(projects, id: \.self) { project in
                    Toggle("Project \(Format.abbreviatePath(project))", isOn: Binding(
                        get: { settings.doneNotifyProjects.contains(project) },
                        set: { on in
                            if on { settings.doneNotifyProjects.insert(project) } else { settings.doneNotifyProjects.remove(project) }
                        }
                    ))
                }
            }

            Section("Quick replies") {
                ForEach($replyRows) { $row in
                    let index = replyRows.firstIndex { $0.id == row.id } ?? 0
                    HStack(spacing: 6) {
                        Text("⌘⇧\(index + 1)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        TextField("Reply", text: $row.text)
                            .labelsHidden()
                        Button { moveReply(row.id, by: -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0)
                        Button { moveReply(row.id, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == replyRows.count - 1)
                        Button { replyRows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                    }
                    .buttonStyle(.borderless)
                }
                Button("Add reply") { replyRows.append(ReplyRow(text: "")) }
                    .disabled(replyRows.count >= QuickReplies.maxCount)
                Text("Shown under the reply box. Click sends, ⌥-click puts it in the box to edit first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onChange(of: replyRows) { _, rows in
                let normalized = QuickReplies.normalize(rows.map(\.text))
                if settings.quickReplies != normalized { settings.quickReplies = normalized }
            }

            Section("Shortcuts") {
                LabeledContent("Show agent list") { HotKeyRecorder(key: $settings.listHotKey) }
                LabeledContent("Open earliest waiting agent") { HotKeyRecorder(key: $settings.waitingHotKey) }
            }

            Section("Launch") {
                Picker("Default space", selection: $settings.defaultSpaceChoice) {
                    Text("Selected space").tag(LaunchSpaceChoice.selected)
                    ForEach(launchSpaces) { Text($0.name).tag(LaunchSpaceChoice.existing($0.id)) }
                    if settings.defaultSpaceChoice.isMissing(from: launchSpaces) {
                        Text("Unknown space (\(settings.defaultSpace))").tag(settings.defaultSpaceChoice)
                    }
                }
                .help("The launch form's starting space when it isn't opened from an agent and the island shows "
                    + "all agents. Selected space: the one Herdr shows; while the Herdr app is closed, the one it showed last")
                .task { launchSpaces = await store.launchSpaces() }
                .onReceive(NotificationCenter.default.publisher(for: .atollSettingsShown)) { _ in
                    Task { launchSpaces = await store.launchSpaces() }
                }
            }

            Section("Agent CLIs") {
                ForEach(Array(settings.customAgentCLIs.enumerated()), id: \.element.command) { index, cli in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(cli.title)
                            Text(AgentCLI.catalog.contains { $0.command == cli.command.lowercased() }
                                 ? "\(cli.command) · replaces built-in" : cli.command)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { cliEdit = CLIEdit(index: index, draft: AgentCLIDraft(cli)) } label: {
                            Image(systemName: "pencil")
                        }
                        .help("Edit")
                        Button { settings.customAgentCLIs.remove(at: index) } label: { Image(systemName: "minus.circle") }
                            .help("Remove")
                    }
                    .buttonStyle(.borderless)
                }
                Button("Add CLI…") { cliEdit = CLIEdit(index: nil, draft: AgentCLIDraft()) }
                Text("Offered in the launch form when your login shell finds the command. Using a built-in "
                    + "command replaces that entry.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $cliEdit) { edit in
            AgentCLIEditor(
                draft: edit.draft,
                isNew: edit.index == nil,
                takenCommands: Set(settings.customAgentCLIs.enumerated().filter { $0.offset != edit.index }
                    .map { $0.element.command.lowercased() }),
                onSave: { cli in
                    if let index = edit.index, settings.customAgentCLIs.indices.contains(index) {
                        // Unchanged: no save, and no new detection.
                        if settings.customAgentCLIs[index] != cli { settings.customAgentCLIs[index] = cli }
                    } else {
                        settings.customAgentCLIs.append(cli)
                    }
                    cliEdit = nil
                },
                onCancel: { cliEdit = nil })
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 520)
        .onAppear {
            replyRows = settings.quickReplies.map { ReplyRow(text: $0) }
            loadScreens()
            monoFamilies = TerminalFont.monospacedFamilies
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        for url in panel.urls.reversed() { settings.rememberFolder(url.path) }
    }

    private func moveReply(_ id: UUID, by delta: Int) {
        guard let index = replyRows.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard replyRows.indices.contains(target) else { return }
        replyRows.swapAt(index, target)
    }

    private var projects: [String] {
        Array(Set(store.agents.map(\.projectPath)).union(settings.doneNotifyProjects)).sorted()
    }

    static func text(_ status: SourceStatus) -> String {
        switch status.connection {
        case .connected: status.isStale ? "Not responding" : "Connected"
        case .connecting: "Connecting…"
        case .offline: "Not running"
        }
    }

    static func color(_ status: SourceStatus) -> Color {
        status.isLive ? .green : (status.connection == .connecting ? .yellow : .gray)
    }

    private var connectionText: String {
        switch store.connection {
        case .connected: store.isStale ? "Not responding" : "Connected"
        case .connecting: "Connecting…"
        case .offline: "Disconnected"
        }
    }

    private var connectionColor: Color {
        store.isLive ? .green : (store.connection == .connecting ? .yellow : .red)
    }

    private func loadScreens() {
        screens = NSScreen.screens.map { ($0.displayID, $0.localizedName) }
    }
}

/// Click, then press the new shortcut (needs ⌘, ⌥ or ⌃). Esc cancels.
struct HotKeyRecorder: View {
    @Binding var key: HotKey
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Press shortcut…" : key.display) {
            recording ? stop() : start()
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }
            if let hotKey = HotKey(event: event) {
                key = hotKey
                stop()
                return nil
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// One folder in Settings: pin / unpin, reorder (pinned), reveal in Finder, delete; flags folders gone from disk.
private struct FolderRow: View {
    @Environment(AppSettings.self) private var settings
    let path: String
    let pinned: Bool
    var isFirst = false
    var isLast = false

    var body: some View {
        let exists = FileManager.default.fileExists(atPath: path)
        HStack(spacing: 6) {
            Text(Format.abbreviatePath(path))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundStyle(exists ? .primary : .secondary)
                .help(path)
            if !exists {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help("Folder no longer exists")
            }
            Spacer()
            if pinned {
                Button { settings.movePinnedFolder(path, by: -1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless)
                    .disabled(isFirst)
                Button { settings.movePinnedFolder(path, by: 1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless)
                    .disabled(isLast)
            }
            Button {
                pinned ? settings.unpinFolder(path) : settings.pinFolder(path)
            } label: {
                Image(systemName: pinned ? "pin.slash" : "pin")
            }
            .buttonStyle(.borderless)
            .help(pinned ? "Unpin" : "Pin to the top of the Folder menu")
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .disabled(!exists)
            .help("Reveal in Finder")
            Button { settings.forgetFolder(path) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(pinned ? "Remove from pinned and recent folders" : "Remove from recent folders")
        }
    }
}

/// One preset in Settings: rename in place, move up / down, delete.
private struct PresetRow: View {
    @Environment(AppSettings.self) private var settings
    let preset: LaunchPreset
    let isFirst: Bool
    let isLast: Bool
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .onSubmit(rename)
                // Clicking away saves too; a blank name snaps back to the old one.
                .onChange(of: editing) { _, focused in if !focused { rename() } }
                .onAppear { name = preset.name }
                .onChange(of: preset.name) { _, new in name = new }
            Text(preset.recipe.task.isEmpty ? "(no task)" : preset.recipe.task)
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 140, alignment: .leading)
                .help(preset.recipe.task)
            Button { move(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .disabled(isFirst)
            Button { move(1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless)
                .disabled(isLast)
            Button { settings.launchPresets = LaunchHistory.deleting(preset.id, from: settings.launchPresets) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete preset")
        }
    }

    private func rename() {
        settings.launchPresets = LaunchHistory.renaming(preset.id, to: name, in: settings.launchPresets)
        name = settings.launchPresets.first { $0.id == preset.id }?.name ?? name
    }

    private func move(_ offset: Int) {
        settings.launchPresets = LaunchHistory.moving(preset.id, by: offset, in: settings.launchPresets)
    }
}

/// Adds or edits an agent CLI for the launch form.
private struct AgentCLIEditor: View {
    @State var draft: AgentCLIDraft
    /// Adding (not editing): typing a built-in command fills in its definition.
    let isNew: Bool
    /// Commands other Settings CLIs already use.
    let takenCommands: Set<String>
    let onSave: (AgentCLI) -> Void
    let onCancel: () -> Void
    /// The problem shows once something was typed, not on a sheet just opened.
    @State private var edited = false

    private var problem: String? {
        if takenCommands.contains(draft.command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return "Another CLI in Settings uses this command"
        }
        return draft.problem?.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                TextField("Command", text: $draft.command, prompt: Text("e.g. aider"))
                    .onChange(of: draft.command) { _, _ in if isNew { draft.followCommand() } }
                TextField("Title", text: $draft.title, prompt: Text("Shown in the launch form"))
                Picker("Starting task", selection: $draft.passing) {
                    Text("Last argument").tag(AgentCLIDraft.Passing.lastArgument)
                    Text("After a flag").tag(AgentCLIDraft.Passing.flag)
                    Text("After arguments").tag(AgentCLIDraft.Passing.subcommand)
                    Text("Not supported").tag(AgentCLIDraft.Passing.unsupported)
                }
                switch draft.passing {
                case .flag:
                    TextField("Flag", text: $draft.flag, prompt: Text("e.g. -i"))
                case .subcommand:
                    TextField("Before the task", text: $draft.withTask, prompt: Text("e.g. run -s -t"))
                    TextField("Without a task", text: $draft.withoutTask, prompt: Text("e.g. session (optional)"))
                case .lastArgument, .unsupported:
                    EmptyView()
                }
                TextField("App words", text: $draft.appWords, prompt: Text("Optional, comma-separated"))
                    .help("Other names the CLI reports to Herdr besides its command, so an agent it runs maps back "
                        + "to this entry")
                TextField("Help signature", text: $draft.helpSignature, prompt: Text("Optional"))
                    .help("Text `<command> --help` must print for the command to count as this CLI; for names other "
                        + "programs also use")
            }
            .formStyle(.grouped)
            if let leftOut = draft.builtInLeftOut {
                Text(leftOut)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            HStack {
                if edited, let problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { if case .success(let cli) = draft.build() { onSave(cli) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
            .padding([.horizontal, .bottom])
        }
        .frame(width: 420)
        .onChange(of: draft) { _, _ in edited = true }
    }
}
