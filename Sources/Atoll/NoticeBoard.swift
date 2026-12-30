import AtollCore
import SwiftUI

/// PROTOTYPE (demo mode only): the agent list on the floating atoll, a wooden board on two posts with a note
/// pinned up per agent. Notes are short; the selected one also says what changed and where. Keys as in the list.
struct NoticeBoard: View {
    @Bindable var model: IslandModel

    static let width: CGFloat = 468
    private static let posts: CGFloat = 30
    private static let wood = PixelColor(0xB9793F).color
    private static let woodLight = PixelColor(0xD39A5A).color
    private static let woodDark = PixelColor(0x8A5430).color

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let choices = model.spaceChoices
            if choices.count > 2 || model.spaceFilter != .all { filter(choices) }
            notes
            footer
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 16)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, Self.posts)
        .background(planks)
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(PixelInk.outline)
        .buttonStyle(PixelButtonStyle())
        .tint(PixelInk.sandWet)
        .environment(\.colorScheme, .light)
        .onAppear { model.validate() }
    }

    private var planks: some View {
        Canvas { context, size in
            let u = PixelFrame.unit
            func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
            }
            let board = CGRect(x: 0, y: 0, width: size.width, height: size.height - Self.posts)
            for x in [size.width * 0.2, size.width * 0.8 - u * 6] {
                fill(x, board.maxY - u * 2, u * 6, Self.posts + u * 2 - u, PixelInk.outline)
                fill(x + u, board.maxY - u * 2, u * 4, Self.posts, Self.woodDark)
                fill(x + u, board.maxY - u * 2, u, Self.posts, Self.wood)
                // Each stands in its own little heap of sand.
                fill(x - u * 2, size.height - u * 3, u * 10, u * 3, PixelInk.sand)
                fill(x - u, size.height - u * 4, u * 8, u, PixelInk.sandLight)
                fill(x - u * 3, size.height - u, u * 12, u, PixelInk.sandWet)
            }
            func layer(_ inset: CGFloat, _ color: Color) {
                context.fill(PaneBox.stepped(board.insetBy(dx: inset, dy: inset), unit: u, steps: 2), with: .color(color))
            }
            layer(0, PixelInk.outline)
            layer(u, Self.wood)
            var y = u * 2
            var plank = 0
            while y < board.maxY - u * 2 {
                fill(u * 2, y, size.width - u * 4, u * 0.5, Self.woodLight)
                // Grain, never the same on two planks.
                for (i, length) in [22, 9, 15].enumerated() {
                    let x = CGFloat((plank * 137 + i * 151) % Int(size.width - 100)) + 20
                    let line = y + CGFloat(8 + i * 8)
                    if line < board.maxY - u * 3 { fill(x, line, CGFloat(length) * 2, 2, Self.woodDark.opacity(0.35)) }
                }
                y += 36
                if y < board.maxY - u * 2 { fill(u, y - 3, size.width - u * 2, 3, Self.woodDark) }
                plank += 1
            }
            for x in [u * 2.5, size.width - u * 3.5] {
                for y in [u * 3, board.maxY - u * 4] { fill(x, y, u, u, PixelInk.outline) }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Filter

    /// Who is out on the atoll (the board always lists everyone). Tab / ⇧Tab cycle.
    private func filter(_ choices: [(SpaceFilter, String)]) -> some View {
        let selected = model.spaceFilter
        return HStack(spacing: 6) {
            carved("Atoll")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(choices, id: \.0) { filter, name in
                        Button { model.setSpaceFilter(filter) } label: {
                            Text(name)
                                .font(.system(size: 11, weight: filter == selected ? .bold : .regular, design: .monospaced))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .foregroundStyle(filter == selected ? PixelInk.outline : PixelInk.cream)
                                .background(PaneBox().fill(filter == selected ? PixelInk.sandLight : Self.woodDark))
                        }
                        .buttonStyle(.plain)
                        .help(filter == .all ? "Show every agent on the atoll"
                              : "Show only \(name) on the atoll; agents elsewhere that need you still show")
                    }
                }
            }
            carved("tab").opacity(0.7)
        }
    }

    private func carved(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(PixelInk.cream)
            .shadow(color: PixelInk.outline.opacity(0.8), radius: 0, x: 1, y: 1)
    }

    // MARK: Notes

    @ViewBuilder
    private var notes: some View {
        if model.store.agents.isEmpty {
            Text(model.store.isLive ? "Nobody here yet." : (model.offlineText ?? "Unknown"))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .background(NotePaper(color: PixelInk.cream, selected: false))
        } else {
            let ordered = model.listAgents
            // Without spaces: everyone in one, untitled.
            let sections = SpaceGrouping.sections(model.listedAgents)?.map { (id: $0.id, name: $0.name, agents: $0.agents) }
                ?? [(id: "", name: "", agents: ordered)]
            let nested = SubAgents.roots(model.store.agents)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(sections, id: \.id) { section in
                                if !section.name.isEmpty {
                                    HStack(spacing: 6) {
                                        carved(section.name)
                                        carved("\(section.agents.count)").opacity(0.7)
                                    }
                                    // A plaque, so the seams don't run through the name.
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(PaneBox().fill(Self.woodDark))
                                    .padding(.top, section.id == sections.first?.id ? 0 : 5)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAddTraits(.isHeader)
                                }
                                ForEach(section.agents) { agent in
                                    AgentNote(model: model, agent: agent, index: ordered.firstIndex { $0.address == agent.address } ?? 0,
                                              nested: nested[agent.address] != nil, now: context.date)
                                        .id(agent.id)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .frame(maxHeight: 470)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: model.selectedAddress) { _, address in
                    guard let address else { return }
                    withAnimation { proxy.scrollTo(address) }
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button { model.openLaunch() } label: { Label("Launch", systemImage: "plus") }
                .help("Launch an agent")
            let unseen = model.store.timeline.unseenCount
            Button { model.openToday() } label: { Label(unseen > 0 ? "Today · \(unseen)" : "Today", systemImage: "clock") }
                .help("Today's finished turns")
            Spacer(minLength: 4)
            carved("↑↓ ↩ talk · esc")
            Button { model.pinned.toggle() } label: { Image(systemName: model.pinned ? "pin.fill" : "pin") }
                .help(model.pinned ? "Stays open when you click elsewhere · click to unpin" : "Keep open when clicking elsewhere")
        }
    }
}

/// One agent's note. Click = it talks.
private struct AgentNote: View {
    let model: IslandModel
    let agent: Agent
    let index: Int
    /// A sub-agent, under whoever started it.
    let nested: Bool
    let now: Date
    @State private var hovered = false

    private var store: AgentStore { model.store }

    var body: some View {
        let selected = model.isSelected(agent)
        HStack(alignment: .top, spacing: 9) {
            AgentSprite(agent: agent, store: store, scale: nested ? 1 : 2)
                .frame(width: nested ? 16 : 32, height: nested ? 16 : 32)
            VStack(alignment: .leading, spacing: 4) {
                heading
                message(selected)
                if selected { details }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, nested ? 6 : 8)
        .background(NotePaper(color: agent.state.needsAttention ? PixelColor(0xFFF0B8).color : PixelInk.cream, selected: selected || hovered))
        .overlay(alignment: .topTrailing) {
            // The pin.
            ZStack {
                PixelInk.outline
                agent.state.color.padding(1.5)
                Color.white.opacity(0.7).frame(width: 2, height: 2).offset(x: -1.5, y: -1.5)
            }
            .frame(width: 9, height: 9)
            .offset(x: -8, y: -3)
            .accessibilityHidden(true)
        }
        .opacity(agent.state == .exited ? 0.6 : 1)
        .padding(.leading, (nested ? 26 : 0) + (selected ? 5 : 0))
        .padding(.trailing, selected ? 0 : 5)
        .overlay(alignment: .leading) {
            if selected { Text("▸").foregroundStyle(PixelInk.cream).fontWeight(.bold).offset(x: nested ? 14 : -9) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openPanel(agent.address) }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent.displayName), \(agent.state.fullLabel)")
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Text(nested ? agent.name ?? agent.displayName : agent.displayName)
                .fontWeight(.bold)
                .lineLimit(1)
                .layoutPriority(1)
            HStack(spacing: 4) {
                Image(systemName: agent.state.symbol).font(.system(size: 9, weight: .bold))
                Text("\(agent.state.label) \(Format.duration(since: agent.stateSince, now: now))")
            }
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(PaneBox().fill(agent.state.color))
            .fixedSize()
            if store.queuedMessages[agent.address] != nil {
                Image(systemName: "tray.full").help("A message is queued for it")
            }
            if store.notifyWhenDone.contains(agent.address) {
                Image(systemName: "bell.fill").help("Notifies when this turn finishes")
            }
            if !agent.sharedTreeWith.isEmpty {
                Image(systemName: "arrow.triangle.branch").help("Shares its working tree with another active agent")
            }
            Spacer(minLength: 2)
            if index < 9 { Text("⌘\(index + 1)").font(.system(size: 10, design: .monospaced)).opacity(0.5).padding(.trailing, 12) }
        }
        .font(.system(size: 12, design: .monospaced))
    }

    @ViewBuilder
    private func message(_ selected: Bool) -> some View {
        if agent.state.isNeedsYou, let preview = agent.waitingPreview {
            // What there is to answer is never cut short.
            Text(preview.title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
            if agent.permissionChoices != nil {
                if let detail = preview.detail {
                    Text(detail).font(.system(size: 11, design: .monospaced)).opacity(0.7).fixedSize(horizontal: false, vertical: true)
                }
                PermissionButtons(agent: agent, store: store, selected: selected)
            } else if let question = agent.questionChoices {
                ListAnswerRow(agent: agent, store: store, wraps: true) { sending in
                    ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                        Button("\(option.key) \(Format.chipTitle(option.label))") {
                            store.respond(.option(option), to: agent.address, episode: agent.waitingSince)
                        }
                        .disabled(sending)
                        .help([option.label, option.detail].compactMap { $0 }.joined(separator: "\n"))
                    }
                }
            }
        } else if let words = agent.lastWords {
            Text(words)
                .font(.system(size: 11, design: .monospaced))
                .opacity(0.75)
                .lineLimit(selected ? 4 : 1)
                .help(words)
        }
        if agent.permissionChoices == nil, agent.questionChoices == nil, let response = store.listAnswers[agent.address] {
            Text(response.label).font(.system(size: 11, design: .monospaced)).opacity(0.7)
        }
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let summary = agent.changeSummary {
                Label(summary.label, systemImage: "plus.forwardslash.minus").lineLimit(1).help(summary.help)
            }
            if !agent.sharedTreeWith.isEmpty {
                let names = agent.sharedTreeWith.compactMap { store.agent($0)?.displayName }.joined(separator: ", ")
                Label("Same working tree as \(names)", systemImage: "arrow.triangle.branch").lineLimit(2)
                if store.worktreeCreator != nil {
                    Button("Launch in new worktree") { model.openLaunchInWorktree(for: agent) }
                        .buttonStyle(.plain)
                        .underline()
                }
            }
            if let since = agent.noOutputSince {
                Text("No output for \(Format.duration(since: since, now: now))")
            }
            Text(Format.abbreviatePath(agent.projectPath)).lineLimit(1).truncationMode(.head)
        }
        .font(.system(size: 10, design: .monospaced))
        .opacity(0.7)
    }
}

/// A sheet with one corner folded up.
private struct NotePaper: View {
    let color: Color
    let selected: Bool

    var body: some View {
        Canvas { context, size in
            func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
            }
            let w = size.width, h = size.height, u: CGFloat = 2, fold = 5
            // Its shadow on the wood, longer when it's lifted.
            fill(u, h - u, w - u * CGFloat(fold), selected ? u * 2 : u, PixelInk.outline.opacity(0.45))
            var sheet = Path()
            sheet.addRect(CGRect(x: 0, y: 0, width: w, height: h - u * CGFloat(fold)))
            for step in 0..<fold {
                sheet.addRect(CGRect(x: 0, y: h - u * CGFloat(fold - step), width: w - u * CGFloat(step + 1), height: u))
            }
            context.fill(sheet, with: .color(color))
            for step in 0..<fold {
                fill(w - u * CGFloat(fold), h - u * CGFloat(fold - step), u * CGFloat(fold - step - 1), u, PixelInk.sandWet.opacity(0.7))
            }
            if selected {
                fill(0, 0, w, u, PixelInk.outline)
                fill(0, 0, u, h, PixelInk.outline)
                fill(w - u, 0, u, h - u * CGFloat(fold), PixelInk.outline)
                fill(0, h - u, w - u * CGFloat(fold), u, PixelInk.outline)
            }
        }
        .accessibilityHidden(true)
    }
}
