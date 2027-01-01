#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Observation

/// One file or folder as the window shows it.
struct Item: Identifiable, Equatable {
    let id = UUID()
    var path: String
    var name: String
    /// photo, video, text, folder, other, or a file ending such as PDF.
    var group: String
    var ext: String
    var words = ""
}

/// Where a tile is and how it looks at one moment.
struct Pose: Equatable {
    var x = 0.0, y = 0.0
    var size = 1.0, stretch = 1.0, turn = 0.0
    var depth = 0.0, opacity = 1.0
}

final class Tile: Identifiable {
    var item: Item
    var id: UUID { item.id }
    var pose = Pose(size: 0.4, opacity: 0)
    /// How far along its journey: 0 is resting, 1 is inside the globe.
    var along = 0.0
    var hold = 0.0
    var late = 0.0
    var shown = true
    init(_ item: Item) { self.item = item }
}

struct Pile: Identifiable {
    var key: String
    var tiles: [Tile]
    var id: String { key }
    var label: String {
        let words = ["photo": "photo", "video": "video", "text": "note", "folder": "folder", "other": "file"]
        return "\(tiles.count) \(words[key] ?? "\(key) file")\(tiles.count == 1 ? "" : "s")"
    }
    /// The label's own place. A reference, so moving it each frame redraws only what reads it.
    let tag: Tag
}

final class Tag { var pose = Pose(opacity: 0) }

/// The globe and everything that moves around it. Only arithmetic: it knows nothing about how it
/// is drawn, so the Mac, the iPhone and the tests all run the same code.
@Observable
final class Stage {
    enum Phase { case hold, flight }
    enum Answer { case none, yes, no }

    private(set) var phase = Phase.hold
    private(set) var answer = Answer.none
    private(set) var piles: [Pile] = []
    private(set) var arrivals: [Pile] = []
    /// Goes up once per frame while anything that is drawn in the window moves.
    private(set) var frame = 0

    @ObservationIgnored var width = 960.0
    @ObservationIgnored var height = 640.0
    @ObservationIgnored var progress = -1.0
    @ObservationIgnored var lost = false          // the connection dropped; the globe dims and breathes
    @ObservationIgnored private(set) var lit = 1.0
    @ObservationIgnored var calling = false
    @ObservationIgnored var reading = false
    @ObservationIgnored var touch = false         // fingers leave no pointer behind
    @ObservationIgnored var calm = false          // the person asked for less motion
    /// Where the pointer or finger is, if it is over the globe.
    @ObservationIgnored var pointer: CGPoint?
    @ObservationIgnored private(set) var time = 6.0
    @ObservationIgnored private(set) var flow = 0.0
    @ObservationIgnored private(set) var lights: [Pose] = Array(repeating: Pose(opacity: 0), count: 16)
    /// The fanned-out pile, and the file in it that a click would open.
    private(set) var open: String?
    private(set) var focused: UUID?

    @ObservationIgnored private var spin = 0.6
    @ObservationIgnored private var drift = 1.0
    @ObservationIgnored private var dwell = 0.0
    @ObservationIgnored private var next: String?

    // MARK: size

    var tall: Bool { height > width }
    var unit: Double { tall ? min(1.1, max(0.72, width / 500)) : max(0.62, min(1.5, min(width / 960, height / 640))) }
    var cx: Double { width / 2 }
    var cy: Double { height * (tall ? 0.46 : 0.47) }
    var radius: Double { (92 + flow * 3) * unit }
    /// How many tiles a fanned pile shows at once.
    var spread: Int { max(4, min(10, Int((width - 90) / 52))) }

    // MARK: contents

    var tiles: [Tile] { piles.flatMap(\.tiles) }
    var landed: [Tile] { arrivals.flatMap(\.tiles) }
    var count: Int { piles.reduce(0) { $0 + $1.tiles.count } }
    var paths: [String] { tiles.map(\.item.path) }
    var summary: String { piles.map(\.label).joined(separator: ", ") }

    private static func gather(_ tiles: [Tile], keeping old: [Pile]) -> [Pile] {
        var order: [Pile] = []
        for tile in tiles {
            if let i = order.firstIndex(where: { $0.key == tile.item.group }) { order[i].tiles.append(tile) }
            else {
                let tag = old.first { $0.key == tile.item.group }?.tag ?? Tag()
                order.append(Pile(key: tile.item.group, tiles: [tile], tag: tag))
            }
        }
        return order
    }

    /// False while something is on its way.
    @discardableResult
    func add(_ items: [Item], from: CGPoint? = nil) -> Bool {
        guard phase == .hold else { return false }
        var have = Set(paths)
        var all = tiles
        var k = 0
        for item in items where have.insert(item.path).inserted {
            let tile = Tile(item)
            tile.pose = Pose(x: from.map { Double($0.x) } ?? cx, y: from.map { Double($0.y) } ?? height,
                             size: 0.4, turn: k % 2 == 0 ? -35 : 35, opacity: 0)
            tile.late = min(1, Double(k) * 0.05)
            k += 1
            all.append(tile)
        }
        piles = Self.gather(all, keeping: piles)
        frame += 1
        return true
    }

    func remove(_ id: UUID) {
        guard phase == .hold else { return }
        piles = Self.gather(tiles.filter { $0.id != id }, keeping: piles)
        focused = nil
        frame += 1
    }

    /// Puts another file in a tile's place. Nil if that file is already here.
    func swap(_ id: UUID, for item: Item) -> UUID? {
        guard phase == .hold, !paths.contains(item.path), let tile = tiles.first(where: { $0.id == id }) else { return nil }
        tile.item = item
        piles = Self.gather(tiles, keeping: piles)
        focused = nil
        frame += 1
        return item.id
    }

    func clear() {
        piles = []
        answer = .none
        progress = -1
        phase = .hold
        close()
        frame += 1
    }

    func send() {
        answer = .none
        close()
        phase = .flight
        for (g, pile) in piles.enumerated() {
            for (j, tile) in pile.tiles.enumerated() {
                tile.along = 0
                tile.hold = Double(g) * 0.32 + Double(min(j, 12)) * 0.09
            }
        }
    }

    func reply(_ yes: Bool) {
        guard phase == .flight, answer != .no else { return }
        answer = yes ? .yes : .no
        if !yes { for (k, tile) in tiles.enumerated() { tile.hold = Double(min(k, 24)) * 0.05 } }
    }

    func arrive(_ items: [Item]) {
        let new = items.prefix(60).map(Tile.init)
        for (k, tile) in new.enumerated() { tile.hold = 0.1 + Double(min(k, 24)) * 0.07 }
        arrivals = Self.gather(new, keeping: [])
        frame += 1
    }

    func forget() { arrivals = []; frame += 1 }

    private func close() { open = nil; focused = nil; dwell = 0; next = nil }

    // MARK: poses

    private static func clamp(_ v: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(b, max(a, v)) }
    private static func mix(_ a: Double, _ b: Double, _ u: Double) -> Double { a + (b - a) * u }
    private static func ease(_ u: Double) -> Double { 1 - pow(1 - u, 3) }
    private static func back(_ u: Double) -> Double { 1 + 2.9 * pow(u - 1, 3) + 1.9 * pow(u - 1, 2) }

    private func gap(_ count: Int) -> Double {
        let n = min(count, spread)
        return n < 2 ? 0 : min(92, min(width - (tall ? 104 : 190), 720) / Double(n - 1))
    }

    private struct Home { var middle = CGPoint.zero; var pose = Pose() }

    private func home(_ g: Int, _ groups: Int, _ j: Int, _ count: Int, fan: Bool) -> Home {
        let reach = min((groups == 1 ? 300 : 346) * unit, width / 2 - (tall ? 62 : 84))
        let flat = tall ? min(1.55, (cy - 96) / reach) : min(0.5, (cy - 78) / reach)
        let a = 2 * Double.pi * Double(g) / Double(groups) + spin, z = sin(a), fan = fan && count > 1
        let s = ((groups > 6 ? 0.72 : 0.9) + 0.13 * z) * Self.mix(0.8, 1, Self.clamp((unit - 0.62) / 0.38))
        let many = min(count, spread)
        var x = 0.0, y = 0.0, r = 0.0
        if fan {
            let c = Double(min(j, many - 1)) - Double(many - 1) / 2
            x = c * gap(count) / s; y = c * c * 2 - 16; r = c * min(4, 20 / Double(many))
        } else if j > 0 {
            let q = Double(min(j, 5)), d = j % 2 == 1 ? 1.0 : -1.0
            x = d * (5 + q * 4.5); y = -q * 2.5; r = d * (2.5 + q * 2.6)
        }
        let edge = tall ? 54.0 : 72.0
        let room = fan ? min(width / 2 - edge, Double(many - 1) * gap(count) / 2) : 0
        let px = Self.clamp(cx + cos(a) * reach, edge + room, width - edge - room)
        let py = Self.clamp(cy + z * reach * flat - 18 + sin(time * 0.8 + Double(g) * 2) * 4, 72, height - 96)
        return Home(middle: CGPoint(x: px, y: py),
                    pose: Pose(x: px + x * s, y: py + y * s, size: fan ? s * 1.04 : s, turn: r + (fan ? 0 : cos(a) * 4),
                               depth: (fan ? 600 : 200) + z * 90 - Double(j)))
    }

    /// A short lean back, then one fast pull straight to the globe, stretching on the way.
    private func into(_ h: Pose, _ u: Double) -> Pose {
        let lean = sin(Self.clamp(u / 0.28) * .pi) * 0.07, k = pow(Self.clamp((u - 0.14) / 0.86), 2.6), d = 1 + lean - k
        let x0 = h.x - cx, y0 = h.y - cy, a = k * 0.5
        let x = x0 * cos(a) - y0 * sin(a), y = x0 * sin(a) + y0 * cos(a)
        let pull = sin(Self.clamp(k * 1.05) * .pi), near = Self.clamp((1 - d - 0.35) / 0.65)
        return Pose(x: cx + x * d, y: cy + y * d, size: h.size * Self.mix(1, 0.05, pow(near, 1.2)),
                    stretch: abs(x) > abs(y) ? 1 + pull * 0.55 : 1 / (1 + pull * 0.55),
                    turn: h.turn * (1 - k), depth: 300, opacity: Self.clamp((1 - u) * 9))
    }

    private func spit(_ h: Pose, _ u: Double, _ i: Int) -> Pose {
        let e = Self.back(u), l = sin(u * .pi)
        return Pose(x: Self.mix(cx, h.x, e) + sin(Double(i) * 2.4) * l * 46,
                    y: Self.mix(cy, h.y, e) - l * (110 + Double(i % 4) * 26) * unit,
                    size: h.size * Self.mix(0.07, 1, Self.ease(Self.clamp(u * 1.5))),
                    turn: h.turn + (1 - u) * (1 - u) * (i % 2 == 1 ? 1 : -1) * 300,
                    depth: 420 - Double(i), opacity: Self.clamp(u * 10))
    }

    private func berth(_ g: Int, _ groups: Int, _ j: Int) -> Pose {
        let step = min(150 * unit, (width - (tall ? 90 : 120)) / Double(groups)), scale = min(1, unit)
        let q = Double(min(j, 5)), d = j == 0 ? 0 : j % 2 == 1 ? 1.0 : -1.0
        return Pose(x: cx + (Double(g) - Double(groups - 1) / 2) * step + d * (3 + q * 3.5), y: height - 122 * scale - q * 2,
                    size: 0.84 * min(1, unit + 0.1), turn: d * (2.5 + q * 2.6), depth: 500 - Double(j))
    }

    // MARK: pointing

    private func inside(_ p: CGPoint, _ h: Home, _ half: Double, _ up: Double, _ down: Double) -> Bool {
        abs(p.x - h.middle.x) < half && p.y > h.middle.y - up && p.y < h.middle.y + down
    }

    private func pile(under p: CGPoint) -> Int? {
        piles.indices.first { inside(p, home($0, piles.count, 0, piles[$0].tiles.count, fan: false), 74, 74, 78) }
    }

    /// Chooses the card under the pointer in the open pile. False if the pointer has left it.
    private func choose(_ p: CGPoint, in g: Int, exactly: Bool = false) -> Bool {
        let pile = piles[g], many = min(pile.tiles.count, spread)
        let fan = home(g, piles.count, 0, pile.tiles.count, fan: true), shut = home(g, piles.count, 0, pile.tiles.count, fan: false)
        let half = Double(many - 1) * gap(pile.tiles.count) / 2 + 96
        guard exactly ? inside(p, fan, half - 30, 96, 84) : inside(p, fan, half, 130, 130) || inside(p, shut, 84, 84, 104) else { return false }
        let place = many < 2 ? 0 : (p.x - fan.middle.x) / gap(pile.tiles.count) + Double(many - 1) / 2
        let j = Int(Self.clamp(place, 0, Double(many - 1)).rounded())
        // Needs a clear move to the next card, so it never flickers between two.
        let old = pile.tiles.firstIndex { $0.id == focused }
        if old == nil || old != j && abs(place - Double(old!)) > 0.6 { focused = pile.tiles[j].id }
        return true
    }

    private func point(_ dt: Double) {
        guard phase == .hold, !reading, let p = pointer else {
            if phase != .hold { close() } else if open != nil, !reading, !touch {
                dwell += dt
                if dwell > 0.35 { close() }
            }
            return
        }
        if let g = piles.firstIndex(where: { $0.key == open }) {
            if choose(p, in: g) { dwell = 0; return }
            dwell += dt
            if dwell < 0.35 { return }
            close()
        }
        let key = pile(under: p).map { piles[$0].key }
        if key != next { next = key; dwell = 0 }
        else if let key {
            dwell += dt
            if dwell > 0.09 { open = key; focused = piles.first { $0.key == key }?.tiles.first?.id; dwell = 0; next = nil }
        }
    }

    /// A click or tap. Returns the file to look at, if it landed on one.
    /// A tap on a closed pile of several only opens the pile.
    func tap(at p: CGPoint) -> UUID? {
        guard phase == .hold else { return nil }
        if let g = piles.firstIndex(where: { $0.key == open }), choose(p, in: g, exactly: touch) { return focused }
        close()
        guard let g = pile(under: p) else { return nil }
        if piles[g].tiles.count == 1 { return piles[g].tiles[0].id }
        open = piles[g].key
        _ = choose(p, in: g)
        return nil
    }

    func arrival(at p: CGPoint) -> UUID? {
        for (g, pile) in arrivals.enumerated() {
            let b = berth(g, arrivals.count, 0)
            if abs(p.x - b.x) < 62, abs(p.y - b.y) < 66 { return pile.tiles[0].id }
        }
        return nil
    }

    // MARK: time

    /// True while nothing but the slow turning is going on.
    var resting: Bool { phase == .hold && progress < 0 && !calling && open == nil && arrivals.allSatisfy { $0.tiles.allSatisfy { $0.along >= 1 } } }

    func step(_ dt: Double) {
        time += dt
        point(dt)
        let steady = pointer != nil && !touch || open != nil || reading
        drift += ((steady ? 0 : 1) - drift) * (1 - exp(-dt * 6))
        if !calm { spin += dt * 0.11 * drift }

        let goal = phase == .hold || answer == .no ? 0.0 : 1.0
        var resting = 0, gone = 0, n = 0
        for g in piles.indices {
            let pile = piles[g], fan = pile.key == open
            for (j, tile) in pile.tiles.enumerated() {
                let k = n
                n += 1
                if phase == .flight {
                    if calm { tile.along = goal }
                    else if tile.hold > 0 { tile.hold -= dt }
                    else if goal > tile.along { tile.along = min(1, tile.along + dt) }
                    else if goal < tile.along { tile.along = max(0, tile.along - dt / 0.95) }
                } else { tile.along = goal }
                if tile.along <= 0 { resting += 1 } else if tile.along >= 1 { gone += 1 }
                tile.shown = j < (fan ? spread : 7) || (tile.along > 0 && tile.along < 1 && j < 40)
                var h = home(g, piles.count, j, pile.tiles.count, fan: fan).pose
                if fan, tile.id == focused {
                    h.depth += 80
                    if pile.tiles.count > 1 { h.y -= 14; h.size *= 1.14; h.turn *= 0.3 }
                }
                if tile.late > 0 { tile.late -= dt; continue }
                let want = tile.along <= 0 ? h
                    : tile.along >= 1 ? Pose(x: cx, y: cy, size: 0.06, depth: 200, opacity: 0)
                    : answer == .no ? spit(h, 1 - tile.along, k) : into(h, tile.along)
                let u = calm ? 1 : 1 - exp(-dt * (tile.along > 0 ? 26 : 9))
                tile.pose.x += (want.x - tile.pose.x) * u
                tile.pose.y += (want.y - tile.pose.y) * u
                tile.pose.size += (want.size - tile.pose.size) * u
                tile.pose.turn += (want.turn - tile.pose.turn) * u
                tile.pose.stretch = want.stretch
                tile.pose.depth = want.depth
                tile.pose.opacity = want.opacity
            }
            let h = home(g, piles.count, 0, pile.tiles.count, fan: fan)
            let still = phase == .hold && pile.tiles.allSatisfy { $0.along <= 0 && $0.late <= 0 }
            var tag = pile.tag.pose
            tag.opacity += ((still ? 1 : 0) - tag.opacity) * (calm ? 1 : 1 - exp(-dt * 8))
            tag.x = h.middle.x
            tag.y = h.middle.y + 64 * h.pose.size + (fan ? 44 : 22)
            tag.depth = h.pose.depth + 20
            pile.tag.pose = tag
        }
        for g in arrivals.indices {
            let all = arrivals[g].tiles
            for (j, tile) in all.enumerated() {
                if calm { tile.along = 1 } else if tile.hold > 0 { tile.hold -= dt } else { tile.along = min(1, tile.along + dt / 0.95) }
                tile.shown = j < 7 || tile.along < 1
                let b = berth(g, arrivals.count, j), e = Self.ease(tile.along), l = sin(tile.along * .pi), i = g * 7 + j
                tile.pose = tile.along >= 1 ? b : Pose(
                    x: Self.mix(cx, b.x, e) + sin(Double(i) * 1.9) * l * 40, y: Self.mix(cy, b.y, Self.back(tile.along)) - l * 70,
                    size: b.size * Self.mix(0.06, 1, e), turn: b.turn + (1 - e) * (i % 2 == 1 ? 1 : -1) * 200,
                    depth: 520 - Double(j), opacity: tile.along <= 0 ? 0 : Self.clamp(tile.along * 8))
            }
            let b = berth(g, arrivals.count, 0)
            let down = all.allSatisfy { $0.along >= 1 }
            arrivals[g].tag.pose = Pose(x: b.x, y: b.y + 72 * b.size + 6, depth: 560, opacity: Self.clamp(arrivals[g].tag.pose.opacity + (down ? dt * 5 : -1)))
        }

        let busy = !lost && (phase == .flight && gone < n || calling || progress >= 0 && progress < 1)
        lit += ((lost ? 0.34 + 0.12 * sin(time * 2.6) : 1) - lit) * (calm ? 1 : 1 - exp(-dt * 5))
        flow += ((busy ? 1 : phase == .flight ? 0.25 : 0) - flow) * (calm ? 1 : 1 - exp(-dt * 3))
        for i in lights.indices {
            let far = (26 + Double(i % 4) * 11) * unit, a = time * (1.5 - Double(i % 4) * 0.22) + Double(i) * 2.4
            let on = phase == .flight && answer == .none && i < gone ? 1.0 : 0
            lights[i].opacity += (on - lights[i].opacity) * (calm ? 1 : 1 - exp(-dt * 4))
            lights[i].x = cx + cos(a) * far * lights[i].opacity
            lights[i].y = cy + sin(a) * far * 0.72 * lights[i].opacity
        }
        if phase == .flight, answer == .no, resting == n { phase = .hold; answer = .none }
        if n > 0 || !arrivals.isEmpty || phase == .flight { frame += 1 }
    }
}
