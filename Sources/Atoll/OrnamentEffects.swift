import AtollCore
import Foundation

/// PROTOTYPE (demo mode only): what travels between the islets. A message is a paper boat from sender to receiver;
/// a finished sub-agent sends a lantern home over its bridge. Whoever it reaches hops.
struct OrnamentEffect {
    enum Kind { case boat, lantern }

    /// One art pixel block, in layout coordinates.
    struct Mark: Equatable {
        var x: Int
        var y: Int
        var width = 1
        var height = 1
        var color: PixelColor
        var opacity = 1.0
    }

    var kind: Kind
    var from: String
    var to: String
    var start: Date

    /// Art pixels per second.
    private var speed: Double { kind == .boat ? 26 : 34 }
    private static let arrival = 0.9

    /// Everything to draw at `now`, and how high the receiver is off the ground; nil once it's over
    /// (or an end of the trip is gone). `depth` is the distance to the nearest sand.
    func frame(at now: Date, in layout: OrnamentLayout, depth: (CGPoint) -> Float) -> (marks: [Mark], hop: Int)? {
        guard let a = layout.islands.first(where: { $0.id == from }), let b = layout.islands.first(where: { $0.id == to }) else { return nil }
        let path: (Double) -> CGPoint = switch kind {
        case .boat: { Self.sail(a.center, b.center, $0) }
        case .lantern: { OrnamentLayout.bridgePoint(a.center, b.center, $0) }
        }
        // A boat travels from shore to shore, a lantern all the way in.
        var ends = (0.0, 1.0)
        if kind == .boat {
            let afloat = (0...60).map { Double($0) / 60 }.filter { depth(path($0)) > 5 }
            guard let first = afloat.first, let last = afloat.last, last > first else { return nil }
            ends = (first, last)
        }
        let length = hypot(b.center.x - a.center.x, b.center.y - a.center.y) * (ends.1 - ends.0)
        let duration = max(Double(length) / speed, 0.6)
        let time = now.timeIntervalSince(start)
        guard time < duration + Self.arrival else { return nil }
        let travelled = min(max(time / duration, 0), 1)
        func at(_ t: Double) -> CGPoint { path(ends.0 + (ends.1 - ends.0) * t) }

        guard travelled < 1 else {
            let after = (time - duration) / Self.arrival
            return (kind == .boat ? Self.splash(at(1), after) : Self.sparkle(b.center, after),
                    Int((abs(sin(min(after * 1.4, 1) * 2 * .pi)) * 4).rounded()))
        }
        return (kind == .boat ? Self.boat(at, travelled, time, depth) : Self.lantern(at, travelled), 0)
    }

    /// A shallow curve, so there and back are different lanes and a boat stays clear of the bridge.
    private static func sail(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = max(hypot(dx, dy), 1)
        let bend = sin(t * .pi) * 15
        return CGPoint(x: a.x + dx * t - dy / length * bend, y: a.y + dy * t + dx / length * bend)
    }

    private static let hull = [
        "....l....",
        "...lls...",
        "..lllss..",
        "ollllssso",
        ".ollssso.",
        "..ooooo..",
    ]
    private static let paper: [Character: PixelColor] = [
        "l": PixelColor(0xFFF8EC), "s": PixelColor(0xE3C9C4), "o": PixelColor(0x4A2440),
    ]

    private static func boat(_ at: (Double) -> CGPoint, _ t: Double, _ time: Double, _ depth: (CGPoint) -> Float) -> [Mark] {
        let p = at(t)
        // Another islet in the way: it passes behind.
        guard depth(p) > 2 else { return [] }
        var marks: [Mark] = []
        for step in 1...4 {
            let wake = at(max(t - Double(step) * 0.05, 0))
            guard depth(wake) > 3 else { continue }
            marks.append(Mark(x: Int(wake.x) - 1, y: Int(wake.y) + step % 2, width: 3, color: PixelColor(0xFFF8EC), opacity: 0.7 - Double(step) * 0.14))
        }
        let bob = Int(time * 3) % 2
        for (r, row) in hull.enumerated() {
            for (c, ch) in row.enumerated() {
                guard let color = paper[ch] else { continue }
                marks.append(Mark(x: Int(p.x) + c - 4, y: Int(p.y) + r - 5 + bob, color: color))
            }
        }
        return marks
    }

    private static func splash(_ p: CGPoint, _ after: Double) -> [Mark] {
        guard after < 0.7 else { return [] }
        let radius = 3 + after * 9
        return (0..<8).map { i in
            let angle = Double(i) / 8 * 2 * .pi
            let up = sin(after / 0.7 * .pi) * 5
            return Mark(x: Int(p.x + cos(angle) * radius), y: Int(p.y + sin(angle) * radius * 0.5 - up), color: PixelColor(0xFFF8EC), opacity: 1 - after)
        }
    }

    private static let light = PixelColor(0xFFD84A)

    private static func lantern(_ at: (Double) -> CGPoint, _ t: Double) -> [Mark] {
        var marks = (1...4).map { step in
            let p = at(max(t - Double(step) * 0.07, 0))
            return Mark(x: Int(p.x), y: Int(p.y) - 2, color: light, opacity: 0.75 - Double(step) * 0.15)
        }
        let p = at(t), x = Int(p.x), y = Int(p.y) - 3
        marks.append(Mark(x: x - 4, y: y - 2, width: 9, height: 5, color: light, opacity: 0.22))
        marks.append(Mark(x: x - 2, y: y - 4, width: 5, height: 9, color: light, opacity: 0.22))
        marks.append(Mark(x: x - 2, y: y - 2, width: 5, height: 5, color: PixelColor(0x4A2440)))
        marks.append(Mark(x: x - 1, y: y - 1, width: 3, height: 3, color: light))
        marks.append(Mark(x: x, y: y, color: PixelColor(0xFFF8EC)))
        return marks
    }

    private static func sparkle(_ p: CGPoint, _ after: Double) -> [Mark] {
        (0..<6).map { i in
            let angle = Double(i) / 6 * 2 * .pi + 0.4
            let radius = 6 + after * 8
            return Mark(x: Int(p.x + cos(angle) * radius), y: Int(p.y - 6 + sin(angle) * radius * 0.8), color: light, opacity: 1 - after)
        }
    }
}
