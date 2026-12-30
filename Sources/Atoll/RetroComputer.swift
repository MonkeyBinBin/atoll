import AppKit
import AtollCore
import SwiftUI

/// PROTOTYPE (demo mode only): an agent's full panel on the floating atoll, as an old computer standing on the
/// desktop. A window of its own: dragged by its title bar, resized at its edges, open until it's closed.
struct RetroComputer: View {
    let model: IslandModel
    let state: OrnamentState

    static let defaultSize = CGSize(width: 760, height: 580)
    static let minSize = CGSize(width: 580, height: 440)

    var body: some View {
        // Only while it's the one in use: a second panel view would answer the same key commands.
        if state.full, case .panel(let address) = model.mode, let agent = model.store.agent(address) {
            VStack(spacing: 0) {
                titleBar(agent)
                AgentPanelView(model: model, agent: agent, computer: true).id(address)
            }
            .padding(PixelFrame.unit * 3)
            .background(casing)
            .buttonStyle(PixelButtonStyle())
            .tint(PixelInk.sand)
            .environment(\.islandAnimating, model.animating)
        }
    }

    private var casing: some View {
        Canvas { context, size in
            let u = PixelFrame.unit
            func layer(_ rect: CGRect, _ color: Color) {
                context.fill(PaneBox.stepped(rect, unit: u, steps: 2), with: .color(color))
            }
            let box = CGRect(origin: .zero, size: size)
            layer(box, PixelInk.outline)
            // Lit from above: a bright top edge, a dark bottom one.
            layer(box.insetBy(dx: u, dy: u), PixelInk.sandWet)
            layer(CGRect(x: u, y: u, width: size.width - u * 2, height: size.height - u * 3), PixelInk.cream)
            layer(CGRect(x: u, y: u * 2, width: size.width - u * 2, height: size.height - u * 4), PixelInk.sandLight)
        }
        .accessibilityHidden(true)
    }

    private func titleBar(_ agent: Agent) -> some View {
        HStack(spacing: 8) {
            Button { model.collapse() } label: { Image(systemName: "xmark") }
                .buttonStyle(PixelButtonStyle(tone: .stop))
                .help("Close (esc)")
            grooves
            AgentSprite(agent: agent, store: model.store).frame(width: 16, height: 16).allowsHitTesting(false)
            Text(agent.displayName)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(PixelInk.outline)
                .lineLimit(1)
                .layoutPriority(1)
                .allowsHitTesting(false) // for the drag handle
            grooves
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 7)
        .padding(.top, 1)
        .background(WindowDragHandle())
    }

    /// Something to grab.
    private var grooves: some View {
        Canvas { context, size in
            for line in 0..<4 {
                context.fill(Path(CGRect(x: 0, y: CGFloat(line) * 4, width: size.width, height: 2)), with: .color(PixelInk.sandWet.opacity(0.55)))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 14)
        .allowsHitTesting(false)
    }
}

/// The glass: dark, with scan lines, switching on like a tube does.
struct TubeScreen: ViewModifier {
    @Environment(\.islandAnimating) private var animating
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    func body(content: Content) -> some View {
        let lit = on || !animating || reduceMotion
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    PaneBox().fill(PixelInk.outline)
                    PaneBox().fill(Self.glass).padding(3)
                }
            }
            // The picture opens from a bright line in the middle. Blinds, because scaling the content itself
            // leaves its AppKit controls behind.
            .overlay {
                VStack(spacing: 0) {
                    blind(lit, edge: .bottom).scaleEffect(y: lit ? 0 : 1, anchor: .top)
                    blind(lit, edge: .top).scaleEffect(y: lit ? 0 : 1, anchor: .bottom)
                }
                .padding(3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay {
                Canvas { context, size in
                    for y in stride(from: CGFloat(3), to: size.height - 3, by: 3) {
                        context.fill(Path(CGRect(x: 3, y: y, width: size.width - 6, height: 1)), with: .color(.black.opacity(0.16)))
                    }
                    // The room's light on the glass.
                    for (x, y, w) in [(11, 8, 15), (8, 11, 3), (8, 14, 3)] {
                        context.fill(Path(CGRect(x: x, y: y, width: w, height: 3)), with: .color(.white.opacity(0.14)))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .environment(\.colorScheme, .dark)
            .onAppear { withAnimation(.easeOut(duration: 0.22).delay(0.05)) { on = true } }
    }

    private static let glass = PixelColor(0x0F1F2A).color

    private func blind(_ lit: Bool, edge: Alignment) -> some View {
        Self.glass.overlay(alignment: edge) { PixelInk.cream.frame(height: 2).padding(.horizontal, 20) }
            .compositingGroup()
    }
}

/// The power light, in the color of the agent's state.
struct PowerLight: View {
    let state: AgentState

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                PixelInk.outline
                state.color.padding(2)
                Color.white.opacity(0.6).frame(width: 2, height: 2).offset(x: -2, y: -2)
            }
            .frame(width: 12, height: 12)
            Text(state.label)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(PixelInk.outline)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Moves its window, as a title bar would.
private struct WindowDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}
