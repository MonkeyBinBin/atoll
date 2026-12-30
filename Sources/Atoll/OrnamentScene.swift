import AppKit
import AtollCore

/// PROTOTYPE (demo mode only): the floating atoll's geometry and pixels. One sandbar per Herdr space, one spot
/// per agent. Everything is in art pixels with the origin at the bottom center, y down (so y is negative):
/// the scene can grow and shrink without moving on the desktop.
struct OrnamentLayout: Equatable {
    struct Island: Equatable {
        var id: String
        var center: CGPoint
        /// Half extents of the sand.
        var rx: CGFloat
        var ry: CGFloat
    }

    var islands: [Island]
    /// Where each agent's feet are.
    var feet: [String: CGPoint]

    static let slot: CGFloat = 20
    static let rowDepth: CGFloat = 13
    /// Water around the sand, including the faded edge.
    static let margin: CGFloat = 26

    static func compute(_ agents: [Agent]) -> OrnamentLayout {
        // By name, not by urgency: a sandbar keeps its place while its agents' states change.
        let groups = Dictionary(grouping: agents) { $0.spaceID ?? "" }.sorted { a, b in
            if a.key.isEmpty != b.key.isEmpty { return b.key.isEmpty }
            return (a.value[0].spaceName ?? "", a.key) < (b.value[0].spaceName ?? "", b.key)
        }
        guard !groups.isEmpty else {
            return OrnamentLayout(islands: [Island(id: "", center: CGPoint(x: 0, y: -margin - 10), rx: 18, ry: 9)], feet: [:])
        }

        var islands: [Island] = []
        var feet: [String: CGPoint] = [:]
        let perRow = groups.count == 1 ? 1 : groups.count <= 4 ? 2 : 3
        var bottom = -margin
        // Front row first, each next one further back.
        for start in stride(from: 0, to: groups.count, by: perRow) {
            let row = groups[start..<min(start + perRow, groups.count)].map { id, members in
                let columns = members.count > 6 ? 4 : min(members.count, 3)
                let rows = (members.count + columns - 1) / columns
                return (id: id, members: members, columns: columns, rows: rows,
                        rx: CGFloat(columns) * slot / 2 + 9, ry: CGFloat(rows) * rowDepth / 2 + 7)
            }
            let gap: CGFloat = 12
            let width = row.reduce(0) { $0 + $1.rx * 2 } + gap * CGFloat(row.count - 1)
            var x = -width / 2
            var top = bottom
            for (index, item) in row.enumerated() {
                // Uneven, so rows don't read as a grid.
                let y = bottom - item.ry - (index.isMultiple(of: 2) ? 0 : 9)
                let center = CGPoint(x: (x + item.rx).rounded(), y: y.rounded())
                islands.append(Island(id: item.id, center: center, rx: item.rx, ry: item.ry))
                x += item.rx * 2 + gap
                top = min(top, y - item.ry)
                // Whoever needs you stands in front.
                let standing = item.members.sorted {
                    ($0.state.needsAttention ? 0 : 1, $0.address) < ($1.state.needsAttention ? 0 : 1, $1.address)
                }
                for (i, agent) in standing.enumerated() {
                    let line = i / item.columns
                    let count = min(item.columns, standing.count - line * item.columns)
                    let dx = (CGFloat(i % item.columns) - CGFloat(count - 1) / 2) * slot
                    let front = center.y + CGFloat(item.rows - 1) * rowDepth / 2 + 3
                    let step: CGFloat = agent.state.needsAttention ? 3 : 0
                    feet[agent.address] = CGPoint(x: (center.x + dx).rounded(), y: (front - CGFloat(line) * rowDepth + step).rounded())
                }
            }
            bottom = top - 14
        }
        return OrnamentLayout(islands: islands, feet: feet)
    }

    /// Half width and height of the canvas that holds it.
    var extent: CGSize {
        CGSize(
            width: (islands.map { abs($0.center.x) + $0.rx + Self.margin }.max() ?? 0).rounded(.up),
            // Room above for the water's far edge, a character or a palm.
            height: (islands.map { -$0.center.y + $0.ry + Self.margin }.max() ?? 0).rounded(.up)
        )
    }

    /// A step of the way to `target`: sandbars rise, sink and drift, agents walk to their new spot.
    func eased(to target: OrnamentLayout, by t: CGFloat) -> OrnamentLayout {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { abs(b - a) < 0.3 ? b : a + (b - a) * t }
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: mix(a.x, b.x), y: mix(a.y, b.y)) }
        var next: [Island] = target.islands.map { goal in
            let from = islands.first { $0.id == goal.id } ?? Island(id: goal.id, center: goal.center, rx: 1, ry: 1)
            return Island(id: goal.id, center: mix(from.center, goal.center), rx: mix(from.rx, goal.rx), ry: mix(from.ry, goal.ry))
        }
        for gone in islands where !target.islands.contains(where: { $0.id == gone.id }) && gone.ry > 1 {
            next.append(Island(id: gone.id, center: gone.center, rx: mix(gone.rx, 0), ry: mix(gone.ry, 0)))
        }
        return OrnamentLayout(islands: next, feet: target.feet.mapValues { $0 }.merging(feet) { goal, from in mix(from, goal) }
            .filter { target.feet[$0.key] != nil })
    }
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

        // Shade under each character.
        let shade = Self.blend(Self.sandWet, (0x3A, 0x30, 0x70), night * 0.4)
        for feet in layout.feet.values {
            let (cx, cy) = canvas(feet)
            for x in -5...4 where cx + x >= 0 { put(cx + x, cy, shade) }
            for x in -4...3 { put(cx + x, cy + 1, shade) }
        }

        // Something growing at the back of each sandbar.
        for (index, island) in layout.islands.enumerated() where island.ry > 6 {
            let art = index % 3 == 2 ? Self.rock : Self.palm
            let side: CGFloat = index.isMultiple(of: 2) ? -1 : 1
            let (bx, by) = canvas(CGPoint(x: island.center.x + side * (island.rx - 7), y: island.center.y - island.ry * 0.45))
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

    private func point(_ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: CGFloat(x) + 0.5 - size.width / 2, y: CGFloat(y) + 0.5 - size.height)
    }

    private func canvas(_ p: CGPoint) -> (Int, Int) {
        (Int((p.x + size.width / 2).rounded()), Int((p.y + size.height).rounded()))
    }

    /// Distance to the nearest sand, in pixels; the outline wobbles so no sandbar is a plain ellipse.
    private func distance(_ p: CGPoint) -> CGFloat {
        var nearest: CGFloat = 99
        for (index, island) in layout.islands.enumerated() where island.ry > 0.5 {
            let dx = p.x - island.center.x, dy = p.y - island.center.y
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
