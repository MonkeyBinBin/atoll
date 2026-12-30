import AppKit
import AtollCore

/// PROTOTYPE (demo mode only): who gets an islet of their own. Sub-agents at rest go back to the islet of whoever
/// started them and are only counted there; the others are joined to it by a bridge.
struct OrnamentCrew: Equatable {
    var shown: [Agent]
    /// Sub-agents counted on a shown agent, by its address.
    var folded: [String: [Agent]] = [:]
    /// Shown sub-agent → the shown agent its bridge leads to.
    var parents: [String: String] = [:]

    /// `lingering`: just finished, still on their islets until their lanterns are home.
    init(_ agents: [Agent], lingering: Set<String> = []) {
        let roots = SubAgents.roots(agents)
        let byAddress = Dictionary(agents.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        func rests(_ agent: Agent) -> Bool {
            guard roots[agent.address] != nil, !lingering.contains(agent.address) else { return false }
            return agent.state == .idle || agent.state == .exited || (agent.state == .done && agent.acknowledged)
        }
        shown = agents.filter { !rests($0) }
        // `roots` only holds agents whose line of parents is here, in one space and free of loops.
        for agent in agents where roots[agent.address] != nil {
            var parent = agent.parent.flatMap { byAddress[$0] }
            while let at = parent, rests(at) { parent = at.parent.flatMap { byAddress[$0] } }
            guard let parent else { continue }
            if rests(agent) { folded[parent.address, default: []].append(agent) } else { parents[agent.address] = parent.address }
        }
    }

    /// The islet an agent is on: its own, or the one it's counted on.
    func host(of address: String) -> String? {
        if shown.contains(where: { $0.address == address }) { return address }
        return folded.first { $0.value.contains { $0.address == address } }?.key
    }
}

/// The floating atoll's geometry: one islet per agent, a lagoon per Herdr space. Everything is in art pixels with
/// the origin at the bottom center, y down (so y is negative): the scene can grow and shrink without moving on
/// the desktop.
struct OrnamentLayout: Equatable {
    struct Island: Equatable {
        /// The agent's address; "" = the empty islet shown without agents.
        var id: String
        var center: CGPoint
        /// Half extents of the sand.
        var rx: CGFloat
        var ry: CGFloat
        /// A sub-agent's: smaller, no palm.
        var small = false

        /// Gives each islet its own outline and plants, the same every time.
        var seed: Int { id.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } }
    }

    struct Bridge: Equatable {
        var from: String
        var to: String
    }

    var islands: [Island]
    /// Where each agent's feet are.
    var feet: [String: CGPoint]
    var bridges: [Bridge] = []

    /// Water around the sand, including the faded edge.
    static let margin: CGFloat = 26

    /// Islets that keep their places among each other.
    private struct Block {
        var islands: [Island]
        var minX: CGFloat { islands.map { $0.center.x - $0.rx }.min() ?? 0 }
        var maxX: CGFloat { islands.map { $0.center.x + $0.rx }.max() ?? 0 }
        var minY: CGFloat { islands.map { $0.center.y - $0.ry }.min() ?? 0 }
        var maxY: CGFloat { islands.map { $0.center.y + $0.ry }.max() ?? 0 }
        var width: CGFloat { maxX - minX }
        var height: CGFloat { maxY - minY }

        func moved(_ dx: CGFloat, _ dy: CGFloat) -> [Island] {
            islands.map { island in
                var island = island
                island.center.x += dx
                island.center.y += dy
                return island
            }
        }

        /// Rows of blocks, centered, wider than high.
        static func pack(_ blocks: [Block], gap: CGSize, stagger: CGFloat) -> Block {
            let area = blocks.reduce(0) { $0 + ($1.width + gap.width) * ($1.height + gap.height) }
            let limit = max((area * 1.9).squareRoot(), blocks.map(\.width).max() ?? 0)
            var rows: [[Block]] = []
            var used: CGFloat = 0
            for block in blocks {
                if rows.isEmpty || used + gap.width + block.width > limit {
                    rows.append([block])
                    used = block.width
                } else {
                    rows[rows.count - 1].append(block)
                    used += gap.width + block.width
                }
            }
            var placed: [Island] = []
            var y: CGFloat = 0
            for row in rows {
                let height = row.map(\.height).max() ?? 0
                var x = -(row.reduce(0) { $0 + $1.width } + gap.width * CGFloat(row.count - 1)) / 2
                for (index, block) in row.enumerated() {
                    // Uneven, so rows don't read as a grid.
                    let drop = index.isMultiple(of: 2) ? 0 : stagger
                    placed += block.moved(x - block.minX, y + (height - block.height) / 2 + drop - block.minY)
                    x += block.width + gap.width
                }
                y += height + (row.count > 1 ? stagger : 0) + gap.height
            }
            return Block(islands: placed)
        }
    }

    static func compute(_ crew: OrnamentCrew) -> OrnamentLayout {
        // By name and address, not by urgency: an islet keeps its place while states change.
        func before(_ a: Agent, _ b: Agent) -> Bool { a.address.compare(b.address, options: .numeric) == .orderedAscending }
        let spaces = Dictionary(grouping: crew.shown) { $0.spaceID ?? "" }.sorted { a, b in
            if a.key.isEmpty != b.key.isEmpty { return b.key.isEmpty }
            return (a.value[0].spaceName ?? "", a.key) < (b.value[0].spaceName ?? "", b.key)
        }
        guard !spaces.isEmpty else {
            return OrnamentLayout(islands: [Island(id: "", center: CGPoint(x: 0, y: -margin - 10), rx: 18, ry: 9)], feet: [:])
        }
        let children = Dictionary(grouping: crew.shown.filter { crew.parents[$0.address] != nil }) { crew.parents[$0.address]! }

        let seas = spaces.map { _, members in
            let families = members.filter { crew.parents[$0.address] == nil }.sorted(by: before).map { root in
                family(root.address) { address in (children[address] ?? []).sorted(by: before).map(\.address) }
            }
            // Families first, so those on their own fill up the rest.
            let ordered = families.filter { $0.islands.count > 1 } + families.filter { $0.islands.count == 1 }
            return Block.pack(ordered, gap: CGSize(width: 12, height: 16), stagger: 6)
        }
        // Further apart: deep water between one space's lagoon and the next.
        let all = Block.pack(seas, gap: CGSize(width: 26, height: 27), stagger: 8)
        let islands = all.moved(-(all.minX + all.maxX) / 2, -all.maxY - margin).map { island in
            var island = island
            island.center = CGPoint(x: island.center.x.rounded(), y: island.center.y.rounded())
            return island
        }
        let waiting = Set(crew.shown.filter { $0.state.needsAttention }.map(\.address))
        let feet = islands.map { island in
            // Whoever needs you comes to the water's edge.
            (island.id, CGPoint(x: island.center.x + (island.small ? 0 : island.plantSide * -2), y: island.center.y + 3 + (waiting.contains(island.id) ? 3 : 0)))
        }
        return OrnamentLayout(
            islands: islands, feet: Dictionary(uniqueKeysWithValues: feet),
            bridges: islands.compactMap { island in crew.parents[island.id].map { Bridge(from: island.id, to: $0) } }
        )
    }

    /// An agent at the back, its sub-agents in rows of up to three in front of it (each with its own in turn).
    private static func family(_ root: String, children: (String) -> [String]) -> Block {
        let head = Island(id: root, center: .zero, rx: 18, ry: 10)
        var generation = children(root)
        var placed = [head]
        var y: CGFloat = 0
        while !generation.isEmpty {
            for start in stride(from: 0, to: generation.count, by: 3) {
                let row = generation[start..<min(start + 3, generation.count)]
                y += 36
                for (index, id) in row.enumerated() {
                    // Never straight below: a bridge behind a character's head can't be seen.
                    let lone: CGFloat = row.count == 1 ? 24 : 0
                    let x = (CGFloat(index) - CGFloat(row.count - 1) / 2) * 42 + lone + (row.count == 3 ? 9 : 0)
                    placed.append(Island(id: id, center: CGPoint(x: x, y: y + (index.isMultiple(of: 2) ? 0 : 5)), rx: 14, ry: 8, small: true))
                }
            }
            generation = generation.flatMap(children)
        }
        return Block(islands: placed)
    }

    /// Along the bridge between two islets, arched a little.
    static func bridgePoint(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t - sin(t * .pi) * 4)
    }

    /// Half width and height of the canvas that holds it.
    var extent: CGSize {
        CGSize(
            width: (islands.map { abs($0.center.x) + $0.rx + Self.margin }.max() ?? 0).rounded(.up),
            // Room above for the water's far edge, a character or a palm.
            height: (islands.map { -$0.center.y + $0.ry + Self.margin }.max() ?? 0).rounded(.up)
        )
    }

    /// A step of the way to `target`: islets rise, sink and drift, their agents with them.
    func eased(to target: OrnamentLayout, by t: CGFloat) -> OrnamentLayout {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { abs(b - a) < 0.3 ? b : a + (b - a) * t }
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: mix(a.x, b.x), y: mix(a.y, b.y)) }
        var next: [Island] = target.islands.map { goal in
            let from = islands.first { $0.id == goal.id } ?? Island(id: goal.id, center: goal.center, rx: 1, ry: 1)
            return Island(id: goal.id, center: mix(from.center, goal.center), rx: mix(from.rx, goal.rx), ry: mix(from.ry, goal.ry), small: goal.small)
        }
        for gone in islands where !target.islands.contains(where: { $0.id == gone.id }) && gone.ry > 1 {
            next.append(Island(id: gone.id, center: gone.center, rx: mix(gone.rx, 0), ry: mix(gone.ry, 0), small: gone.small))
        }
        return OrnamentLayout(islands: next, feet: target.feet.mapValues { $0 }.merging(feet) { goal, from in mix(from, goal) }
            .filter { target.feet[$0.key] != nil }, bridges: target.bridges)
    }
}

extension OrnamentLayout.Island {
    /// Which side its palm or rock is on.
    var plantSide: CGFloat { seed.isMultiple(of: 2) ? -1 : 1 }
}

/// Draws a layout into a small bitmap, shown enlarged by whole numbers.
struct OrnamentPainter {
    struct Glow {
        var at: CGPoint
        var color: PixelColor
    }

    typealias RGB = (UInt8, UInt8, UInt8)

    var layout: OrnamentLayout
    /// Canvas size; the layout's origin is at its bottom center.
    var size: CGSize
    var water: RGB
    var waterDeep: RGB
    var crest: RGB
    /// 0 day … 1 night.
    var night: Double
    var glows: [Glow]
    var gray: Bool
    /// Wave clock, in ticks; nil = a still frame.
    var tick: Int

    private static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    private static let palm = [
        "....gggg...gggg..",
        "..ggGGggg.ggGGgg.",
        ".gGG..ggGgGg..GGg",
        "gG...gGGgGGgg...G",
        "g...gG.gGg.Ggg..g",
        "...gG.tcTc..Gg...",
        "...g...tT....g...",
        "........tT.......",
        "........tT.......",
        ".........tT......",
        ".........tT......",
        ".........tT......",
        "........tT.......",
        "........tT.......",
        "........tT.......",
        ".......tT........",
        ".......tT........",
        "......ttTT.......",
    ]
    private static let rock = [
        "...rrr...",
        "..rrrRR..",
        ".rrrRRRR.",
        "rrrRRrrRR",
        "rRRRrrRRR",
        "RRRRRRRRR",
    ]

    /// Distance to the sand for every canvas pixel (negative on land): the costly part, and the same for every
    /// frame until the sandbars move, so the caller keeps it.
    func distances() -> [Float] {
        let w = Int(size.width), h = Int(size.height)
        var field = [Float](repeating: 99, count: w * h)
        for y in 0..<h { for x in 0..<w { field[y * w + x] = Float(distance(point(x, y))) } }
        return field
    }

    func image(field: [Float]) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, field.count == w * h else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)

        func put(_ x: Int, _ y: Int, _ c: RGB) {
            guard x >= 0, y >= 0, x < w, y < h else { return }
            var c = c
            if gray {
                let v = UInt8((Int(c.0) * 3 + Int(c.1) * 6 + Int(c.2)) / 14)
                c = (v, v, v)
            }
            let i = (y * w + x) * 4
            pixels[i] = c.0; pixels[i + 1] = c.1; pixels[i + 2] = c.2; pixels[i + 3] = 255
        }

        for y in 0..<h {
            for x in 0..<w {
                let d = field[y * w + x]
                let p = point(x, y)
                let color: RGB
                if d < 0 {
                    color = d < -3 ? Self.sandLight : Self.sand
                } else if y >= 1, field[(y - 1) * w + x] < 0 || (y >= 2 && field[(y - 2) * w + x] < 0) {
                    // The sandbar's wet front edge gives it height.
                    color = Self.sandWet
                } else if d < 14 {
                    // Foam breathing in and out around the sand, then shallow and deeper water.
                    let lap = Float(tick.positive(8) < 4 ? 2.2 : 3.2)
                    if d >= lap - 1, d < lap {
                        color = Self.foam
                    } else {
                        color = d < 6 ? Self.blend(water, crest, 0.35) : water
                    }
                } else {
                    // The edge dissolves into the desktop instead of ending in a line.
                    let fade = (d - 17) / 6 * 16
                    guard d < 23, Float(Self.bayer[(y & 3) * 4 + (x & 3)]) >= fade else { continue }
                    color = waterDeep
                }
                var shown = night > 0 && d < 0 ? Self.blend(color, (0x6A, 0x5C, 0xB0), night * 0.4) : color
                // Wave crests drifting across open water.
                if d > 6, d < 17, y % 5 == 2, (x + (y * 7) - tick / 2 * (y % 2 == 0 ? 1 : -1)).positive(23) < 4 {
                    shown = Self.blend(shown, crest, 0.55)
                }
                // A waiting or failed agent lights the sand and water around it.
                for glow in glows {
                    let dx = (p.x - glow.at.x) / 15, dy = (p.y - glow.at.y) / 9
                    let r = dx * dx + dy * dy
                    let pulse = tick.positive(6) < 3 ? 1.0 : 0.82
                    if r < pulse { shown = Self.blend(shown, glow.color.rgb, r < 0.45 ? 0.75 : 0.4) }
                }
                put(x, y, shown)
            }
        }

        for bridge in layout.bridges { draw(bridge, field: field, put: put) }

        // Shade under each character.
        let shade = Self.blend(Self.sandWet, (0x3A, 0x30, 0x70), night * 0.4)
        for feet in layout.feet.values {
            let (cx, cy) = canvas(feet)
            for x in -5...4 where cx + x >= 0 { put(cx + x, cy, shade) }
            for x in -4...3 { put(cx + x, cy + 1, shade) }
        }

        // Something growing at the back of most islets.
        for island in layout.islands where island.ry > 6 {
            let kind = island.seed / 2 % 4
            guard !island.small || kind == 0 else { continue }
            let art = island.small || kind == 1 ? Self.rock : Self.palm
            let side = island.plantSide
            let (bx, by) = canvas(CGPoint(x: island.center.x + side * (island.rx - 5), y: island.center.y - island.ry * 0.3))
            for (r, row) in art.enumerated() {
                for (c, ch) in row.enumerated() {
                    let dx = side < 0 ? c - row.count / 2 : row.count / 2 - c
                    guard let color = Self.artColors[ch] else { continue }
                    put(bx + dx, by - art.count + 1 + r, night > 0 ? Self.blend(color, (0x24, 0x1C, 0x50), night * 0.5) : color)
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Planks between two islets, over the water only.
    private func draw(_ bridge: OrnamentLayout.Bridge, field: [Float], put: (Int, Int, RGB) -> Void) {
        guard let a = layout.islands.first(where: { $0.id == bridge.from }), let b = layout.islands.first(where: { $0.id == bridge.to }) else { return }
        let w = Int(size.width), h = Int(size.height)
        let dx = b.center.x - a.center.x, dy = b.center.y - a.center.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }
        func dim(_ color: RGB) -> RGB { night > 0 ? Self.blend(color, (0x24, 0x1C, 0x50), night * 0.45) : color }
        let plank = dim(PixelColor(0xD9A066).rgb), seam = dim(PixelColor(0x9A6238).rgb), rail = dim(PixelColor(0x5B3423).rgb)
        let shadow = Self.blend(waterDeep, (0x10, 0x18, 0x30), 0.35)
        func stamp(_ color: (Int, Double) -> RGB, drop: CGFloat) {
            for step in 0...Int(length * 2) {
                let along = Double(step) / 2
                let p = OrnamentLayout.bridgePoint(a.center, b.center, along / length)
                for side in stride(from: -2.5, through: 2.5, by: 0.5) {
                    let (x, y) = canvas(CGPoint(x: p.x - dy / length * side, y: p.y + dx / length * side + drop))
                    // On to the sand by a pixel, so it doesn't float.
                    guard x >= 0, y >= 0, x < w, y < h, field[y * w + x] > -1.5 else { continue }
                    put(x, y, color(Int(along), side))
                }
            }
        }
        stamp({ _, _ in shadow }, drop: 3)
        stamp({ along, side in abs(side) >= 2 ? rail : along.isMultiple(of: 3) ? seam : plank }, drop: 0)
    }

    private func point(_ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: CGFloat(x) + 0.5 - size.width / 2, y: CGFloat(y) + 0.5 - size.height)
    }

    private func canvas(_ p: CGPoint) -> (Int, Int) {
        (Int((p.x + size.width / 2).rounded()), Int((p.y + size.height).rounded()))
    }

    /// Distance to the nearest sand, in pixels; the outline wobbles so no sandbar is a plain ellipse.
    private func distance(_ p: CGPoint) -> CGFloat {
        var nearest: CGFloat = 99
        for island in layout.islands where island.ry > 0.5 {
            let dx = p.x - island.center.x, dy = p.y - island.center.y
            // Too far to be seen from here.
            guard abs(dx) < island.rx + 34, abs(dy) < island.ry + 34 else { continue }
            let index = island.seed % 97
            let e = sqrt(pow(dx / island.rx, 2) + pow(dy / island.ry, 2))
            let length = sqrt(dx * dx + dy * dy)
            // Along the ray from the center: how far past the outline.
            var d = e < 0.001 ? -island.ry : length * (1 - 1 / e)
            let angle = atan2(dy, dx)
            d += sin(angle * 3 + CGFloat(index) * 2.1) * 1.3 + sin(angle * 5 + CGFloat(index)) * 0.7
            // Smooth minimum: the lagoons of neighbours flow together.
            let k: CGFloat = 7
            let mix = min(max(0.5 + 0.5 * (nearest - d) / k, 0), 1)
            let joined = nearest * (1 - mix) + d * mix - k * mix * (1 - mix)
            nearest = min(nearest, d) < 3 ? min(nearest, d) : joined
        }
        return nearest
    }

    private static let sandLight = PixelColor(0xFFE2B5).rgb
    private static let sand = PixelColor(0xF0BE86).rgb
    private static let sandWet = PixelColor(0xB97A55).rgb
    private static let foam = PixelColor(0xFFF8EC).rgb
    private static let artColors: [Character: RGB] = [
        "g": PixelColor(0x4FA85A).rgb, "G": PixelColor(0x2F7A46).rgb, "t": PixelColor(0x9A6238).rgb,
        "T": PixelColor(0x6E4226).rgb, "r": PixelColor(0xA8A2B0).rgb, "R": PixelColor(0x736C80).rgb,
        "c": PixelColor(0xC98A4B).rgb,
    ]

    static func blend(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        func mix(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8(min(max(Double(x) + (Double(y) - Double(x)) * t, 0), 255)) }
        return (mix(a.0, b.0), mix(a.1, b.1), mix(a.2, b.2))
    }
}

private extension Int {
    /// Non-negative remainder.
    func positive(_ n: Int) -> Int { ((self % n) + n) % n }
}
