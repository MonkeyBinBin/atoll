import SwiftUI

/// The rounded boxes inside the panes. On the floating atoll they get the stepped corners of its pixel art.
struct PaneBox: InsettableShape {
    /// Only one display style is up at a time, and its panes are built after this is set. A shape can't read
    /// the environment, hence a global.
    nonisolated(unsafe) static var pixel = false

    var cornerRadius: CGFloat = 99
    private var inset: CGFloat = 0

    init(cornerRadius: CGFloat = 99) { self.cornerRadius = cornerRadius }

    func inset(by amount: CGFloat) -> PaneBox {
        var box = self
        box.inset += amount
        return box
    }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        guard Self.pixel else {
            let radius = max(min(cornerRadius, rect.width / 2, rect.height / 2) - inset, 0)
            return Path(roundedRect: rect, cornerRadius: radius)
        }
        return Self.stepped(rect, unit: 2, steps: rect.height > 30 ? 2 : 1)
    }

    /// A rectangle whose corners go down in square steps.
    static func stepped(_ rect: CGRect, unit: CGFloat, steps: Int) -> Path {
        guard rect.width > unit * 4, rect.height > unit * 4 else { return Path(rect) }
        let n = CGFloat(steps)
        // One corner as (along, down) offsets, from the top edge to the side.
        var corner: [CGPoint] = []
        for i in 0..<steps {
            let i = CGFloat(i)
            corner.append(CGPoint(x: (n - i) * unit, y: i * unit))
            corner.append(CGPoint(x: (n - i) * unit, y: (i + 1) * unit))
        }
        corner.append(CGPoint(x: 0, y: n * unit))
        var path = Path()
        path.addLines(
            corner.reversed().map { CGPoint(x: rect.minX + $0.x, y: rect.minY + $0.y) }
                + corner.map { CGPoint(x: rect.maxX - $0.x, y: rect.minY + $0.y) }
                + corner.reversed().map { CGPoint(x: rect.maxX - $0.x, y: rect.maxY - $0.y) }
                + corner.map { CGPoint(x: rect.minX + $0.x, y: rect.maxY - $0.y) }
        )
        path.closeSubpath()
        return path
    }
}

/// Colors of the atoll's own UI, from its sprites and sand.
enum PixelInk {
    /// The sprites' outline.
    static let outline = PixelColor(0x4A2440).color
    static let sandLight = PixelColor(0xFFE2B5).color
    static let sand = PixelColor(0xE9B27A).color
    static let sandWet = PixelColor(0xB97A55).color
    static let cream = PixelColor(0xFFF8EC).color
}

/// A frame drawn in art pixels, with an optional tail pointing at whoever it belongs to.
struct PixelFrame: View {
    enum Edge { case left, right, top, bottom }

    struct Tail: Equatable {
        var edge: Edge
        /// Distance of the tip along that edge, from the top or left.
        var at: CGFloat
    }

    /// Points per art pixel.
    static let unit: CGFloat = 3
    /// How far a tail sticks out.
    static let tailLength: CGFloat = unit * 4

    var fill: Color
    /// nil = no sand rim, just the outline.
    var rim = true
    var tail: Tail?
    /// Free room around the frame for the tail.
    var room = EdgeInsets()

    var body: some View {
        Canvas { context, size in
            let u = Self.unit
            let box = CGRect(x: room.leading, y: room.top, width: size.width - room.leading - room.trailing,
                             height: size.height - room.top - room.bottom)
            func layer(_ inset: CGFloat, _ color: Color, shorter: CGFloat = 0) {
                var rect = box.insetBy(dx: inset, dy: inset)
                rect.size.height -= shorter
                context.fill(PaneBox.stepped(rect, unit: u, steps: 2), with: .color(color))
            }
            layer(0, PixelInk.outline)
            if rim {
                layer(u, PixelInk.sandWet)
                layer(u, PixelInk.sandLight, shorter: u)
                layer(u * 2, PixelInk.outline.opacity(0.55))
            }
            let inner = rim ? u * 3 : u
            layer(inner, fill)
            if let tail { draw(tail, box: box, context: context) }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ tail: Tail, box: CGRect, context: GraphicsContext) {
        let u = Self.unit
        let along = tail.edge == .top || tail.edge == .bottom ? (box.minX, box.maxX) : (box.minY, box.maxY)
        let tip = min(max(tail.at, along.0 + u * 8), along.1 - u * 8)
        /// A slice `out` pixels past the edge, `half` pixels to each side of the tip.
        func slice(_ out: Int, _ half: Int, _ color: Color) {
            guard half >= 0 else { return }
            let across = tip - (CGFloat(half) + 0.5) * u, length = CGFloat(half * 2 + 1) * u
            let rect = switch tail.edge {
            case .left: CGRect(x: box.minX - CGFloat(out) * u, y: across, width: u, height: length)
            case .right: CGRect(x: box.maxX + CGFloat(out - 1) * u, y: across, width: u, height: length)
            case .top: CGRect(x: across, y: box.minY - CGFloat(out) * u, width: length, height: u)
            case .bottom: CGRect(x: across, y: box.maxY + CGFloat(out - 1) * u, width: length, height: u)
            }
            context.fill(Path(rect), with: .color(color))
        }
        // out 0 is the frame's own outline: open it so the tail grows out of the rim.
        for out in 1...4 { slice(out, 4 - out, PixelInk.outline) }
        for out in 0...3 { slice(out, 3 - out, rim ? PixelInk.sandLight : fill) }
    }
}

/// A chunky key cut from sand (or green / red), pushed in while pressed.
struct PixelButtonStyle: ButtonStyle {
    enum Tone {
        case sand, go, stop

        var face: Color {
            switch self {
            case .sand: PixelInk.sand
            case .go: PixelColor(0x9BDB86).color
            case .stop: PixelColor(0xF58A78).color
            }
        }

        var light: Color {
            switch self {
            case .sand: PixelInk.sandLight
            case .go: PixelColor(0xD3F7C4).color
            case .stop: PixelColor(0xFFC2B5).color
            }
        }

        var shade: Color {
            switch self {
            case .sand: PixelInk.sandWet
            case .go: PixelColor(0x5A9A4E).color
            case .stop: PixelColor(0xB84A44).color
            }
        }
    }

    var tone = Tone.sand
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(PixelInk.outline)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.top, 4)
            .padding(.bottom, 6)
            .offset(y: pressed ? 1 : 0)
            .background {
                Canvas { context, size in
                    let box = CGRect(origin: .zero, size: size)
                    func layer(_ rect: CGRect, _ color: Color) {
                        context.fill(PaneBox.stepped(rect, unit: 2, steps: 1), with: .color(color))
                    }
                    let inner = box.insetBy(dx: 2, dy: 2)
                    layer(box, PixelInk.outline)
                    layer(inner, pressed ? tone.face : tone.shade)
                    if !pressed {
                        layer(CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height - 2), tone.light)
                        layer(CGRect(x: inner.minX, y: inner.minY + 2, width: inner.width, height: inner.height - 4), tone.face)
                    }
                }
            }
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

/// A square box, filled when on.
struct PixelCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                Canvas { context, _ in
                    func px(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: Color) {
                        context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
                    }
                    px(0, 0, 12, 12, PixelInk.sandWet)
                    px(2, 2, 8, 8, PixelInk.outline)
                    if configuration.isOn { px(3, 3, 6, 6, PixelInk.sandLight) }
                }
                .frame(width: 12, height: 12)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

extension View {
    /// A pixel button on the floating atoll; elsewhere the system's, `bordered` when asked.
    @ViewBuilder
    func paneButton(_ tone: PixelButtonStyle.Tone = .sand, bordered: Bool = false) -> some View {
        if PaneBox.pixel {
            buttonStyle(PixelButtonStyle(tone: tone))
        } else if bordered {
            buttonStyle(.bordered)
        } else {
            self
        }
    }

    @ViewBuilder
    func paneCheckbox() -> some View {
        if PaneBox.pixel { toggleStyle(PixelCheckboxStyle()) } else { toggleStyle(.checkbox) }
    }

    /// A picker whose closed state is a pixel button showing `current` (the system's pop-up can't be restyled).
    @ViewBuilder
    func panePicker(current: String) -> some View {
        if PaneBox.pixel {
            Menu { pickerStyle(.inline).labelsHidden() } label: { Text(current + " ▾") }
        } else {
            self
        }
    }

    @ViewBuilder
    func paneField() -> some View {
        if PaneBox.pixel {
            textFieldStyle(.plain)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(PaneBox(cornerRadius: 5).fill(Color.black.opacity(0.3)))
                .overlay(PaneBox(cornerRadius: 5).strokeBorder(PixelInk.sandWet.opacity(0.7), lineWidth: 2))
        } else {
            textFieldStyle(.roundedBorder)
        }
    }
}

/// The little sandbar under the character in a panel's header.
struct PixelIslet: View {
    var body: some View {
        Canvas { context, size in
            func row(_ y: Int, _ width: Int, _ color: Color) {
                context.fill(Path(CGRect(x: size.width / 2 - CGFloat(width), y: CGFloat(y * 2), width: CGFloat(width * 2), height: 2)),
                             with: .color(color))
            }
            row(0, 13, PixelInk.sandLight)
            row(1, 17, PixelInk.sandLight)
            row(2, 19, PixelInk.sand)
            row(3, 17, PixelInk.sandWet)
        }
        .frame(width: 40, height: 8)
    }
}

/// An agent speaking up on the floating atoll.
struct PixelBubble: View {
    let symbol: String
    let title: String
    let detail: String
    let color: Color
    var tailX: CGFloat
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title).fontWeight(.bold)
            Text(detail).opacity(0.7)
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(PixelInk.outline)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { color.frame(height: 3).padding(.horizontal, 9).padding(.bottom, 3) }
        .padding(.top, PixelFrame.tailLength)
        .fixedSize()
        .background(PixelFrame(fill: PixelInk.cream, rim: false, tail: .init(edge: .top, at: tailX),
                               room: EdgeInsets(top: PixelFrame.tailLength, leading: 0, bottom: 0, trailing: 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
