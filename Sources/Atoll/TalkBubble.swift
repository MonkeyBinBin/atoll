import AppKit
import AtollCore
import SwiftUI

/// What an agent on the floating atoll says when clicked. `words` are spoken letter by letter; `request` is what
/// it wants to do, word for word from its screen, and always shown whole and at once: the answer depends on it.
struct AgentSpeech: Equatable {
    var words: String
    var request: String?
    var requestDetail: String?

    init(_ agent: Agent, reading: Bool) {
        let said = agent.lastWords?.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = said.flatMap { $0.isEmpty ? nil : $0 }
        switch agent.state {
        case .needsYou(.auth):
            words = "I can't get in. Could you sign in for me?"
        case .needsYou(let kind):
            let preview = agent.waitingPreview
            if agent.questionChoices != nil || kind == .question {
                words = preview?.title ?? last ?? (reading ? "Hmm…" : "I have a question for you.")
                requestDetail = agent.questionChoices == nil ? preview?.detail : nil
            } else {
                words = preview != nil ? "May I do this?" : last ?? (reading ? "Hmm…" : "I need you to look at something.")
                request = preview?.title
                requestDetail = preview?.detail
            }
        case .working: words = last ?? "I'm on it."
        case .done: words = last ?? "All done!"
        case .idle: words = last ?? "Ready when you are."
        case .error: words = last.map { "Something went wrong: \($0)" } ?? "Something went wrong."
        case .starting: words = "Just getting here…"
        case .exited: words = "That's me done here. Bye!"
        case .unknown: words = "…"
        }
    }
}

/// The clicked character talking: name plate, words, and your answers as a list of choices, like a game's
/// dialogue. Everything else (screen, diffs, keys) is in the full panel behind "Terminal".
struct TalkBubble: View {
    let model: IslandModel
    let state: OrnamentState
    let agent: Agent

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spoken = 0
    @State private var draft = ""
    /// The answered agent had moved on, so nothing was sent.
    @State private var missed = false
    @FocusState private var focused: Bool

    static let width: CGFloat = 372
    /// Room for the tail on one side and the name plate on the other.
    private static let room = PixelFrame.tailLength

    private var store: AgentStore { model.store }
    private var speech: AgentSpeech { AgentSpeech(agent, reading: store.isReadingWaitingScreen(agent.address)) }
    private var takesText: Bool { agent.replyMode.isText || agent.replyMode == .textAndKeys }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            words
            if agent.state.isNeedsYou { answers }
            if takesText { reply }
            footer
        }
        .padding(.horizontal, 15)
        .padding(plateOnTop ? .top : .bottom, 19)
        .padding(plateOnTop ? .bottom : .top, 12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Self.room)
        .background(PixelFrame(fill: PixelInk.cream, rim: false, tail: state.tail,
                               room: EdgeInsets(top: Self.room, leading: 0, bottom: Self.room, trailing: 0)))
        .overlay(alignment: plateOnTop ? .topLeading : .bottomLeading) { plate }
        .foregroundStyle(PixelInk.outline)
        .font(.system(size: 12, design: .monospaced))
        .buttonStyle(PixelButtonStyle())
        .tint(PixelInk.sandWet)
        .environment(\.colorScheme, .light)
        .task(id: speech.words) { await speak() }
        .onAppear {
            focused = takesText
            model.panelHasDraft = false
            takePrefill()
        }
        .onDisappear {
            state.speaking = nil
            // What's typed comes along to the computer, or is there again next time.
            if !Self.blank(draft) { model.draftPrefill[agent.address] = draft }
        }
        .onChange(of: takesText) { _, takes in if takes { focused = true } }
        .onChange(of: draft) { _, text in model.panelHasDraft = !Self.blank(text) }
        .onChange(of: model.draftPrefill[agent.address]) { _, _ in takePrefill() }
        .onChange(of: model.replyFocusRequest) { _, _ in if takesText { focused = true } }
        .onChange(of: model.queueRequest) { _, _ in queue() }
        .onChange(of: model.quickReplyRequest) { _, request in
            guard let request, takesText, settings.quickReplies.indices.contains(request.index) else { return }
            say(settings.quickReplies[request.index])
        }
    }

    // MARK: Words

    /// On the edge the tail isn't on.
    private var plateOnTop: Bool { state.tail?.edge != .top }

    private var plate: some View {
        HStack(spacing: 6) {
            Image(systemName: agent.state.symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 16, height: 14)
                .background(PaneBox().fill(agent.state.color))
            Text(agent.displayName).fontWeight(.bold)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Format.duration(since: agent.stateSince, now: context.date)).opacity(0.65)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(PaneBox().fill(PixelInk.sand))
        .overlay(PaneBox().strokeBorder(PixelInk.outline, lineWidth: 2))
        .frame(maxWidth: Self.width - 40, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.displayName), \(agent.state.fullLabel)")
    }

    @ViewBuilder
    private var words: some View {
        let speech = speech
        // The whole text holds the place, so the bubble doesn't grow while it's spoken.
        Text(Self.partial(speech.words, spoken))
            .lineLimit(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { spoken = speech.words.count }
            .accessibilityLabel(speech.words)
        if let request = speech.request {
            Text(request)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(PaneBox(cornerRadius: 6).fill(PixelInk.sandLight))
        }
        if let detail = speech.requestDetail {
            Text(detail)
                .opacity(0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let summary = agent.changeSummary, !summary.isEmpty {
            Button {
                expand()
                store.showChanges()
            } label: {
                Label(summary.label, systemImage: "plus.forwardslash.minus").opacity(0.7)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, design: .monospaced))
            .help("Show the changed files and diffs")
        }
    }

    /// The rest is there but invisible.
    private static func partial(_ text: String, _ count: Int) -> AttributedString {
        var shown = AttributedString(String(text.prefix(count)))
        var rest = AttributedString(String(text.dropFirst(count)))
        rest.foregroundColor = .clear
        shown.append(rest)
        return shown
    }

    private func speak() async {
        let count = speech.words.count
        guard model.animating, !reduceMotion else {
            spoken = count
            return
        }
        spoken = 0
        state.speaking = agent.address
        defer { state.speaking = nil }
        // Long messages speak faster: never more than about a second and a half.
        let step = max(count / 50, 1)
        while spoken < count {
            do { try await Task.sleep(for: .milliseconds(28)) } catch { return }
            spoken = min(spoken + step, count)
        }
    }

    // MARK: Answers

    @ViewBuilder
    private var answers: some View {
        let response = store.listAnswers[agent.address]
        let sending: Bool = if case .sending = response { true } else { false }
        VStack(alignment: .leading, spacing: 2) {
            if agent.permissionChoices != nil {
                choice("Go ahead", mark: "⌘Y", help: "Approve this once (the dialog's plain \"Yes\")", answer: .allow)
                choice("No, don't", mark: "⌘N", help: "Reject (the dialog's \"No\")", answer: .deny)
            } else if let question = agent.questionChoices {
                ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                    choice(option.label, detail: option.detail, mark: option.key, help: "Pick this one", answer: .option(option))
                }
            } else if agent.state == .needsYou(.auth) {
                TalkChoice(title: "Open the terminal to sign in", mark: "") { Task { await openTerminalApp() } }
            } else if agent.replyMode == .keys, !store.isReadingWaitingScreen(agent.address) {
                // Not a dialog we can read: its keys only make sense next to its screen.
                TalkChoice(title: "Let me see your screen", mark: "", action: expand)
            }
        }
        .disabled(sending)
        .opacity(sending ? 0.5 : 1)
        if let response {
            Text(response.label).font(.system(size: 11, design: .monospaced)).opacity(0.7)
        }
    }

    private func choice(_ title: String, detail: String? = nil, mark: String, help: String, answer: ListAnswer) -> some View {
        TalkChoice(title: title, detail: detail, mark: mark) {
            // `episode`: the dialog shown here; if it's another one by now, nothing is sent.
            store.respond(answer, to: agent.address, episode: agent.waitingSince)
        }
        .help(help)
    }

    private func openTerminalApp() async {
        // Its errors are shown in the full panel.
        if await store.openInHerdr(agent.address) != nil { expand() }
    }

    // MARK: Reply

    @ViewBuilder
    private var reply: some View {
        let sent = store.sendStates[agent.address]
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 6) {
                TextField(agent.state.isNeedsYou ? "Answer…" : "Say something…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(PaneBox(cornerRadius: 6).fill(Color.white))
                    .overlay(PaneBox(cornerRadius: 6).strokeBorder(PixelInk.sandWet, lineWidth: 2))
                    .focused($focused)
                    .onSubmit { submit() }
                    .disabled(sent?.isInFlight == true)
                if store.canQueue(agent.address), store.queuedMessages[agent.address] == nil {
                    Button("Later", action: queue)
                        .disabled(Self.blank(draft))
                        .help("Send this when the current turn ends (⌥↩)")
                }
                Button("Say") { submit() }
                    .disabled(Self.blank(draft) || sent?.isInFlight == true)
                    .help("Send (↩)")
            }
            .commandCompletion(
                model: model, draft: $draft, focused: focused,
                tool: agent.tool, cwd: agent.projectPath, onSubmit: { submit() }
            )
            if agent.state == .done || agent.state == .idle, !settings.quickReplies.isEmpty {
                FlowLayout(spacing: 5, lineSpacing: 4) {
                    ForEach(Array(settings.quickReplies.enumerated()), id: \.offset) { index, text in
                        Button { say(text) } label: {
                            Text(Format.chipTitle(text))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(PaneBox().fill(PixelInk.sandLight))
                        }
                        .buttonStyle(.plain)
                        .disabled(sent?.isInFlight == true)
                        .help("\(text) (⌘⇧\(index + 1))")
                    }
                }
                .font(.system(size: 11, design: .monospaced))
            }
            Group {
                if let queued = store.queuedMessages[agent.address] {
                    HStack(spacing: 6) {
                        Text("\(queued.status.title): \(queued.text)").lineLimit(1).opacity(0.7)
                        if queued.status != .sending {
                            Button("Cancel") { store.cancelQueued(agent.address) }.buttonStyle(.plain).underline()
                        }
                    }
                }
                if missed {
                    Text("No longer waiting, so nothing was sent.").opacity(0.7)
                } else if case .failed(let error) = sent {
                    Text("Not sent: \(error.message)").foregroundStyle(PixelColor(0xB03A34).color).lineLimit(2)
                } else if let sent {
                    Text(sent.label).opacity(0.7)
                }
            }
            .font(.system(size: 11, design: .monospaced))
        }
    }

    private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        let text = draft
        guard !Self.blank(text), store.sendStates[agent.address]?.isInFlight != true else { return }
        draft = ""
        say(text) { if Self.blank(draft) { draft = text } }
    }

    /// An answer only goes to the dialog shown here; `onFailure` when it didn't go out.
    private func say(_ text: String, onFailure: @escaping @MainActor () -> Void = {}) {
        missed = false
        guard store.sendStates[agent.address]?.isInFlight != true else { return }
        if agent.state.isNeedsYou {
            store.reply(text, to: agent.address, episode: agent.waitingSince) { result in
                if result == nil { missed = true }
                switch result {
                case nil, .failed: onFailure()
                default: break
                }
            }
        } else if !store.send(text, to: agent.address, completion: { if case .failed = $0 { onFailure() } }) {
            onFailure()
        }
    }

    private func queue() {
        // One already waiting is replaced in the full panel, which asks first.
        guard store.canQueue(agent.address), store.queuedMessages[agent.address] == nil, !Self.blank(draft) else { return }
        if store.queue(draft, for: agent.address) { draft = "" }
    }

    private func takePrefill() {
        guard let text = model.draftPrefill.removeValue(forKey: agent.address) else { return }
        draft = Self.blank(draft) ? text : text + "\n" + draft
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if agent.state == .working {
                let interrupt = store.interruptState(agent.address)
                Button(interrupt.label) { store.pressInterrupt(agent.address) }
                    .buttonStyle(PixelButtonStyle(tone: interrupt == .confirming ? .stop : .sand))
                    .disabled(interrupt == .interrupting)
            }
            let others = store.agents.filter { $0.state.isNeedsYou && $0.address != agent.address }.count
            if others > 0 {
                Button("Next (\(others))") { model.openNextWaiting() }
                    .help("Next waiting agent (⌘])")
            }
            Spacer(minLength: 0)
            Button("Terminal", action: expand)
                .help("Its screen, changes and keys")
        }
    }

    private func expand() { state.full = true }
}

/// One of your lines; the pointer picks it out the way a game's cursor would.
private struct TalkChoice: View {
    let title: String
    var detail: String?
    let mark: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("▸").opacity(hovered ? 1 : 0.35)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.semibold)
                    if let detail { Text(detail).font(.system(size: 11, design: .monospaced)).opacity(0.7) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(mark).opacity(0.55)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(PaneBox().fill(hovered ? PixelInk.sand : PixelInk.sandLight.opacity(0.45)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
