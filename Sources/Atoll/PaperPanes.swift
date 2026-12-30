import AtollCore
import SwiftUI

/// PROTOTYPE (demo mode only): the launch form on the floating atoll, a recruiting poster on an unrolled scroll.
struct RecruitScroll: View {
    let model: IslandModel

    static let width: CGFloat = 520
    private static let roll: CGFloat = 21

    var body: some View {
        LaunchFormView(model: model)
            .fontDesign(.monospaced)
            .padding(.horizontal, 12)
            .padding(.vertical, Self.roll - 2)
            .frame(width: Self.width)
            .fixedSize(horizontal: false, vertical: true)
            .background(scroll)
            .foregroundStyle(PixelInk.outline)
            .buttonStyle(PixelButtonStyle())
            .menuStyle(.button)
            .tint(PixelInk.bark)
            .environment(\.colorScheme, .light)
    }

    private var scroll: some View {
        Canvas { context, size in
            let u = PixelFrame.unit
            func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
            }
            let left = u * 4, right = size.width - u * 4
            fill(left, Self.roll / 2, right - left, size.height - Self.roll, PixelInk.outline)
            fill(left + u, Self.roll / 2, right - left - u * 2, size.height - Self.roll, PixelInk.sandLight)
            fill(left + u * 2, Self.roll / 2, right - left - u * 4, size.height - Self.roll, PixelInk.cream)
            // Nicks along both edges.
            for (i, y) in stride(from: Self.roll + 24, to: size.height - Self.roll - 12, by: 47).enumerated() {
                let x = i.isMultiple(of: 2) ? left : right - u
                context.blendMode = .clear
                fill(x, y, u, u * 2, .black)
                context.blendMode = .normal
                fill(i.isMultiple(of: 2) ? x + u : x - u, y, u, u * 2, PixelInk.outline)
            }
            for top in [0, size.height - Self.roll] {
                // The rolled-up ends, lit from above, with their knobs.
                fill(0, top + u * 2, size.width, Self.roll - u * 4, PixelInk.outline)
                fill(u, top + u * 3, size.width - u * 2, Self.roll - u * 6, PixelInk.bark)
                let paper = CGRect(x: u * 2, y: top, width: size.width - u * 4, height: Self.roll)
                context.fill(PaneBox.stepped(paper, unit: u, steps: 1), with: .color(PixelInk.outline))
                fill(paper.minX + u, top + u, paper.width - u * 2, Self.roll - u * 2, PixelInk.sandLight)
                fill(paper.minX + u, top + u, paper.width - u * 2, u, PixelInk.cream)
                fill(paper.minX + u, top + Self.roll - u * 3, paper.width - u * 2, u * 2, PixelInk.sand)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Who to launch, as the characters they'll be.
struct RecruitPicker: View {
    let options: [LaunchOption]
    let selected: String
    let store: AgentStore
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(options) { option in
                    let on = option.id == selected
                    Button { pick(option.id) } label: {
                        VStack(spacing: 4) {
                            AgentSprite(agent: Agent(address: option.id, tool: option.tool, state: on ? .working : .idle), store: store, scale: 2)
                                .frame(width: 32, height: 32)
                            Text(option.title)
                                .font(.system(size: 11, weight: on ? .bold : .regular, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minWidth: 84)
                        .background(PaneBox(cornerRadius: 6).fill(on ? PixelInk.sand : PixelInk.sandLight.opacity(0.5)))
                        .overlay(PaneBox(cornerRadius: 6).strokeBorder(on ? PixelInk.outline : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// PROTOTYPE (demo mode only): today's finished turns on the floating atoll, as the page of a ship's log, newest
/// first. A click on an entry lets that agent talk.
struct ShipLog: View {
    @Bindable var model: IslandModel
    @Environment(AppSettings.self) private var settings
    /// nil = everyone.
    @State private var filter: String?

    static let width: CGFloat = 500
    /// From the page's left edge to its red margin line.
    private static let margin: CGFloat = 58
    private static let binding: CGFloat = 30

    private var store: AgentStore { model.store }

    var body: some View {
        let all = Array(store.timeline.entries.reversed())
        let entries = all.filter { filter == nil || $0.address == filter }
        VStack(alignment: .leading, spacing: 0) {
            header(all)
                .padding(.leading, Self.margin + 10)
                .padding(.bottom, 10)
            if entries.isEmpty {
                Text(!settings.todayTimeline ? "The Today timeline is off in Settings."
                     : filter == nil ? "Calm seas. No finished turns yet today." : "No finished turns for this agent.")
                    .opacity(0.7)
                    .padding(.leading, Self.margin + 10)
                    .padding(.vertical, 24)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            LogLine(entry: entry, agent: store.agent(entry.address), store: store, margin: Self.margin) {
                                model.openPanel(entry.address)
                            }
                        }
                    }
                }
                .frame(maxHeight: 430)
                .fixedSize(horizontal: false, vertical: true)
            }
            footer(all)
                .padding(.leading, Self.margin + 10)
                .padding(.top, 10)
        }
        .padding(.leading, Self.binding)
        .padding(.trailing, 20)
        .padding(.vertical, 20)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(book)
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(PixelInk.outline)
        .buttonStyle(PixelButtonStyle())
        .menuStyle(.button)
        .tint(PixelInk.bark)
        .environment(\.colorScheme, .light)
        .onChange(of: all.map(\.address)) { _, addresses in
            if let filter, !addresses.contains(filter) { self.filter = nil }
        }
    }

    private func header(_ all: [TimelineEntry]) -> some View {
        HStack(spacing: 8) {
            Text("Ship's log").font(.system(size: 15, weight: .heavy, design: .monospaced))
            Text(Date().formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))).opacity(0.65)
            Spacer(minLength: 4)
            let names = all.reduce(into: [(address: String, name: String)]()) { list, entry in
                if !list.contains(where: { $0.address == entry.address }) { list.append((entry.address, entry.displayName)) }
            }
            Picker("Agent", selection: $filter) {
                Text("Everyone").tag(String?.none)
                ForEach(names, id: \.address) { Text($0.name).tag(Optional($0.address)) }
            }
            .panePicker(current: names.first { $0.address == filter }?.name ?? "Everyone")
            .frame(maxWidth: 190, alignment: .trailing)
            .disabled(names.isEmpty)
        }
    }

    private func footer(_ all: [TimelineEntry]) -> some View {
        HStack(spacing: 8) {
            Button { model.escape() } label: { Label("Board", systemImage: "list.bullet") }
                .help("Back to the notice board (esc)")
            Button("Clear") {
                filter = nil
                store.clearTimeline()
            }
            .disabled(all.isEmpty)
            .help("Forget today's entries (they are only in memory)")
            Spacer(minLength: 4)
            let unseen = store.timeline.unseenCount
            if unseen > 0 { Text("\(unseen) unread").font(.system(size: 11, design: .monospaced)).opacity(0.65) }
            Button { model.pinned.toggle() } label: { Image(systemName: model.pinned ? "pin.fill" : "pin") }
                .help(model.pinned ? "Stays open when you click elsewhere · click to unpin" : "Keep open when clicking elsewhere")
        }
    }

    private var book: some View {
        Canvas { context, size in
            let u = PixelFrame.unit
            func box(_ rect: CGRect, _ color: Color) {
                context.fill(PaneBox.stepped(rect, unit: u, steps: 1), with: .color(color))
            }
            func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
            }
            let cover = PixelColor(0x2F5D73).color, coverDark = PixelColor(0x1F4256).color
            box(CGRect(origin: .zero, size: size), PixelInk.outline)
            box(CGRect(x: u, y: u, width: size.width - u * 2, height: size.height - u * 2), cover)
            fill(u, u * 2, u * 5, size.height - u * 4, coverDark)
            // The pages under this one.
            box(CGRect(x: u * 4, y: u * 3, width: size.width - u * 6, height: size.height - u * 6), PixelInk.outline)
            fill(u * 5, u * 4, size.width - u * 8, size.height - u * 8, PixelInk.sand)
            fill(u * 5, u * 4, size.width - u * 9, size.height - u * 9, PixelInk.sandLight)
            fill(u * 5, u * 4, size.width - u * 10, size.height - u * 10, PixelInk.cream)
            // Shade toward the spine, and the thread that holds it.
            fill(u * 5, u * 4, u, size.height - u * 10, PixelInk.sand.opacity(0.7))
            fill(u * 6, u * 4, u, size.height - u * 10, PixelInk.sandLight)
            for y in stride(from: 30, to: size.height - 24, by: 42) {
                fill(u * 2, y, u * 5, u, PixelInk.outline)
                fill(u * 2, y - u, u * 5, u, PixelInk.cream)
            }
            fill(Self.binding + Self.margin, u * 4, 1.5, size.height - u * 10, PixelColor(0xD9776C).color.opacity(0.7))
            // Ribbon.
            let ribbon = size.width - 44
            fill(ribbon, 0, u * 4, u * 5, PixelInk.outline)
            fill(ribbon + u, 0, u * 2, u * 4, PixelColor(0xE0564F).color)
        }
        .accessibilityHidden(true)
    }
}

private struct LogLine: View {
    let entry: TimelineEntry
    /// nil once it's gone.
    let agent: Agent?
    let store: AgentStore
    let margin: CGFloat
    let open: () -> Void
    @State private var hovered = false

    private var name: String {
        entry.displayName.hasSuffix(" · \(entry.projectName)") ? entry.displayName : "\(entry.displayName) · \(entry.projectName)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(Format.clock.string(from: entry.at)).fontWeight(entry.unseen ? .bold : .regular)
                if entry.unseen {
                    Text("new")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(PixelInk.cream)
                        .padding(.horizontal, 4)
                        .background(PaneBox().fill(PixelColor(0xC9483F).color))
                }
            }
            .frame(width: margin - 8, alignment: .trailing)
            .padding(.trailing, 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let agent {
                        AgentSprite(agent: agent, store: store).frame(width: 16, height: 16)
                    }
                    Text(name).fontWeight(.bold).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        Image(systemName: entry.state.symbol).font(.system(size: 9, weight: .bold))
                        Text(entry.gone ? "\(entry.state.label) · gone" : entry.state.label)
                    }
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(PaneBox().fill(entry.state.color))
                    .fixedSize()
                }
                if let words = entry.lastWords {
                    Text(words).lineLimit(3).opacity(0.8).help(words)
                }
                if let changes = entry.changes {
                    Text(changes).font(.system(size: 11, design: .monospaced)).opacity(0.6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .background(hovered && !entry.gone ? PixelInk.sandLight.opacity(0.6) : .clear)
        .overlay(alignment: .bottom) { PixelColor(0x7FA6B8).color.opacity(0.45).frame(height: 1.5) }
        .opacity(entry.gone ? 0.55 : 1)
        .contentShape(Rectangle())
        // Gone: nobody left to talk to.
        .onTapGesture { if !entry.gone { open() } }
        .onHover { hovered = $0 }
        .help(entry.gone ? "This agent is no longer around" : "Talk to \(entry.displayName)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([
            Format.clock.string(from: entry.at), name, entry.state.label, entry.changes, entry.lastWords,
            entry.unseen ? "unread" : nil, entry.gone ? "gone" : nil,
        ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(entry.gone ? [] : .isButton)
    }
}
