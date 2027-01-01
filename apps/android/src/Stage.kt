package io.github.knaka94.tachyon

import android.net.Uri
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/** One file or folder as the window shows it. `uri` is set for what has been saved to Downloads. */
class Item(val path: String, val name: String, val group: String, val ext: String, val words: String = "", val uri: Uri? = null)

/** Where a tile is and how it looks at one moment. */
data class Pose(
    var x: Double = 0.0, var y: Double = 0.0, var size: Double = 1.0, var stretch: Double = 1.0,
    var turn: Double = 0.0, var depth: Double = 0.0, var opacity: Double = 1.0,
)

class Tile(var item: Item) {
    var pose = Pose(size = 0.4, opacity = 0.0)
    /** How far along its journey: 0 is resting, 1 is inside the globe. */
    var along = 0.0
    var hold = 0.0
    var late = 0.0
    var shown = true
}

class Pile(val key: String, val tiles: MutableList<Tile>, var tag: Pose) {
    val label: String
        get() {
            val word = when (key) { "photo", "video", "folder" -> key; "text" -> "note"; "other" -> "file"; else -> "$key file" }
            return "${tiles.size} $word${if (tiles.size == 1) "" else "s"}"
        }
}

/** The globe and everything that moves around it. Only arithmetic, and the same as the other versions. */
class Stage {
    enum class Phase { HOLD, FLIGHT }
    enum class Answer { NONE, YES, NO }
    private class Home(val x: Double, val y: Double, val pose: Pose)

    var phase = Phase.HOLD; private set
    var answer = Answer.NONE; private set
    var piles: List<Pile> = emptyList(); private set
    var arrivals: List<Pile> = emptyList(); private set

    var width = 400.0
    var height = 640.0
    var progress = -1.0
    var lost = false
    var lit = 1.0; private set
    var calling = false
    var reading = false
    var calm = false
    /** Where the finger is, if it is on the globe. */
    var finger: Pair<Double, Double>? = null
    var time = 6.0; private set
    var flow = 0.0; private set
    val lights = List(16) { Pose(opacity = 0.0) }
    var open: String? = null; private set
    var focused: Tile? = null; private set
    private var spin = 0.6
    private var drift = 1.0

    val tall get() = height > width
    val unit get() = if (tall) (width / 500).coerceIn(0.72, 1.1) else min(width / 960, height / 640).coerceIn(0.62, 1.5)
    val cx get() = width / 2
    val cy get() = height * (if (tall) 0.46 else 0.47)
    val radius get() = (92 + flow * 3) * unit
    private val spread get() = ((width - 90) / 52).toInt().coerceIn(4, 10)

    val tiles get() = piles.flatMap { it.tiles }
    val landed get() = arrivals.flatMap { it.tiles }
    val count get() = piles.sumOf { it.tiles.size }
    val paths get() = tiles.map { it.item.path }
    val summary get() = piles.joinToString(", ") { it.label }

    private fun gather(all: List<Tile>, old: List<Pile>): List<Pile> {
        val order = LinkedHashMap<String, Pile>()
        for (t in all) order.getOrPut(t.item.group) { Pile(t.item.group, mutableListOf(), old.find { it.key == t.item.group }?.tag ?: Pose(opacity = 0.0)) }.tiles += t
        return order.values.toList()
    }

    fun add(items: List<Item>, from: Pair<Double, Double>? = null): Boolean {
        if (phase != Phase.HOLD) return false
        val have = paths.toHashSet()
        val fresh = items.filter { have.add(it.path) }.mapIndexed { k, item ->
            Tile(item).apply {
                pose = Pose(from?.first ?: cx, from?.second ?: height, 0.4, turn = if (k % 2 == 0) -35.0 else 35.0, opacity = 0.0)
                late = min(1.0, k * 0.05)
            }
        }
        piles = gather(tiles + fresh, piles)
        return true
    }

    fun remove(tile: Tile) {
        if (phase != Phase.HOLD) return
        piles = gather(tiles - tile, piles)
        focused = null
    }

    /** Puts another file in a tile's place. False if that file is already here. */
    fun swap(tile: Tile, item: Item): Boolean {
        if (phase != Phase.HOLD || item.path in paths || tile !in tiles) return false
        tile.item = item
        piles = gather(tiles, piles)
        focused = null
        return true
    }

    fun clear() {
        piles = emptyList()
        answer = Answer.NONE
        progress = -1.0
        phase = Phase.HOLD
        close()
    }

    fun send() {
        answer = Answer.NONE
        close()
        phase = Phase.FLIGHT
        piles.forEachIndexed { g, pile -> pile.tiles.forEachIndexed { j, t -> t.along = 0.0; t.hold = g * 0.32 + min(j, 12) * 0.09 } }
    }

    fun reply(yes: Boolean) {
        if (phase != Phase.FLIGHT || answer == Answer.NO) return
        answer = if (yes) Answer.YES else Answer.NO
        if (!yes) tiles.forEachIndexed { k, t -> t.hold = min(k, 24) * 0.05 }
    }

    fun arrive(items: List<Item>) {
        arrivals = gather(items.take(60).mapIndexed { k, item -> Tile(item).apply { hold = 0.1 + min(k, 24) * 0.07 } }, emptyList())
    }

    fun forget() { arrivals = emptyList() }

    private fun close() { open = null; focused = null }

    // Poses

    private fun mix(a: Double, b: Double, u: Double) = a + (b - a) * u
    private fun unitOf(v: Double) = v.coerceIn(0.0, 1.0)
    private fun between(v: Double, a: Double, b: Double) = min(b, max(a, v))
    private fun ease(u: Double) = 1 - (1 - u).pow(3)
    private fun back(u: Double) = 1 + 2.9 * (u - 1).pow(3) + 1.9 * (u - 1).pow(2)
    private fun gap(count: Int): Double {
        val n = min(count, spread)
        return if (n < 2) 0.0 else min(92.0, min(width - (if (tall) 104 else 190), 720.0) / (n - 1))
    }

    private fun home(g: Int, groups: Int, j: Int, count: Int, fanned: Boolean): Home {
        val reach = min((if (groups == 1) 300 else 346) * unit, width / 2 - (if (tall) 62 else 84))
        val flat = if (tall) min(1.55, (cy - 96) / reach) else min(0.5, (cy - 78) / reach)
        val a = 2 * PI * g / groups + spin
        val z = sin(a)
        val fan = fanned && count > 1
        val s = ((if (groups > 6) 0.72 else 0.9) + 0.13 * z) * mix(0.8, 1.0, unitOf((unit - 0.62) / 0.38))
        val many = min(count, spread)
        var x = 0.0; var y = 0.0; var r = 0.0
        if (fan) {
            val c = min(j, many - 1) - (many - 1) / 2.0
            x = c * gap(count) / s; y = c * c * 2 - 16; r = c * min(4.0, 20.0 / many)
        } else if (j > 0) {
            val q = min(j, 5).toDouble(); val d = if (j % 2 == 1) 1 else -1
            x = d * (5 + q * 4.5); y = -q * 2.5; r = d * (2.5 + q * 2.6)
        }
        val edge = if (tall) 54.0 else 72.0
        val room = if (fan) min(width / 2 - edge, (many - 1) * gap(count) / 2) else 0.0
        val px = between(cx + cos(a) * reach, edge + room, width - edge - room)
        val py = between(cy + z * reach * flat - 18 + sin(time * 0.8 + g * 2) * 4, 72.0, height - 96)
        return Home(px, py, Pose(px + x * s, py + y * s, if (fan) s * 1.04 else s, turn = r + (if (fan) 0.0 else cos(a) * 4),
            depth = (if (fan) 600 else 200) + z * 90 - j))
    }

    /** A short lean back, then one fast pull straight to the globe, stretching on the way. */
    private fun into(h: Pose, u: Double): Pose {
        val lean = sin(unitOf(u / 0.28) * PI) * 0.07
        val k = unitOf((u - 0.14) / 0.86).pow(2.6)
        val d = 1 + lean - k
        val x0 = h.x - cx; val y0 = h.y - cy; val a = k * 0.5
        val x = x0 * cos(a) - y0 * sin(a); val y = x0 * sin(a) + y0 * cos(a)
        val pull = sin(unitOf(k * 1.05) * PI); val near = unitOf((1 - d - 0.35) / 0.65)
        return Pose(cx + x * d, cy + y * d, h.size * mix(1.0, 0.05, near.pow(1.2)),
            if (abs(x) > abs(y)) 1 + pull * 0.55 else 1 / (1 + pull * 0.55), h.turn * (1 - k), 300.0, unitOf((1 - u) * 9))
    }

    private fun spit(h: Pose, u: Double, i: Int): Pose {
        val e = back(u); val l = sin(u * PI)
        return Pose(mix(cx, h.x, e) + sin(i * 2.4) * l * 46, mix(cy, h.y, e) - l * (110 + (i % 4) * 26) * unit,
            h.size * mix(0.07, 1.0, ease(unitOf(u * 1.5))), turn = h.turn + (1 - u) * (1 - u) * (if (i % 2 == 1) 1 else -1) * 300,
            depth = 420.0 - i, opacity = unitOf(u * 10))
    }

    private fun berth(g: Int, groups: Int, j: Int): Pose {
        val step = min(150 * unit, (width - (if (tall) 90 else 120)) / groups)
        val q = min(j, 5).toDouble(); val d = if (j == 0) 0 else if (j % 2 == 1) 1 else -1
        return Pose(cx + (g - (groups - 1) / 2.0) * step + d * (3 + q * 3.5), height - 122 * min(1.0, unit) - q * 2,
            0.84 * min(1.0, unit + 0.1), turn = d * (2.5 + q * 2.6), depth = 500.0 - j)
    }

    // Touch

    private fun inside(x: Double, y: Double, h: Home, half: Double, up: Double, down: Double) =
        abs(x - h.x) < half && y > h.y - up && y < h.y + down

    private fun pileAt(x: Double, y: Double) =
        piles.indices.firstOrNull { inside(x, y, home(it, piles.size, 0, piles[it].tiles.size, false), 74.0, 74.0, 78.0) }

    /** Chooses the card under the finger in the open pile. False if the finger is outside it. */
    private fun choose(x: Double, y: Double, g: Int, exactly: Boolean): Boolean {
        val pile = piles[g]; val n = pile.tiles.size; val many = min(n, spread)
        val fan = home(g, piles.size, 0, n, true)
        val half = (many - 1) * gap(n) / 2 + 96
        if (!if (exactly) inside(x, y, fan, half - 30, 96.0, 84.0) else inside(x, y, fan, half, 130.0, 130.0)) return false
        val place = if (many < 2) 0.0 else (x - fan.x) / gap(n) + (many - 1) / 2.0
        val j = between(place, 0.0, many - 1.0).roundToInt()
        // Needs a clear move to the next card, so it never flickers between two.
        val old = pile.tiles.indexOf(focused)
        if (old < 0 || old != j && abs(place - old) > 0.6) focused = pile.tiles[j]
        return true
    }

    /** Slides along an open pile. */
    fun slide(x: Double, y: Double) {
        finger = x to y
        val g = piles.indexOfFirst { it.key == open }
        if (phase == Phase.HOLD && g >= 0) choose(x, y, g, false)
    }

    /** Returns the file to look at, if the tap landed on one. A tap on a closed pile of several only opens it. */
    fun tap(x: Double, y: Double): Tile? {
        if (phase != Phase.HOLD) return null
        val now = piles.indexOfFirst { it.key == open }
        if (now >= 0 && choose(x, y, now, true)) return focused
        close()
        val g = pileAt(x, y) ?: return null
        if (piles[g].tiles.size == 1) return piles[g].tiles[0]
        open = piles[g].key
        choose(x, y, g, false)
        return null
    }

    /** Whether a tap at this spot is on the small cross of the chosen card. */
    fun onCross(x: Double, y: Double): Tile? {
        val t = focused ?: return null
        val (w, h) = size(t.item, null)
        val cx = t.pose.x + w / 2 * t.pose.size; val cy = t.pose.y - h / 2 * t.pose.size
        return if (phase == Phase.HOLD && open != null && (x - cx).pow(2) + (y - cy).pow(2) < 24.0 * 24) t else null
    }

    fun arrivalAt(x: Double, y: Double): Tile? {
        arrivals.forEachIndexed { g, pile ->
            val b = berth(g, arrivals.size, 0)
            if (abs(x - b.x) < 62 && abs(y - b.y) < 66) return pile.tiles[0]
        }
        return null
    }

    /** A card's size. `aspect` is its picture's width over height, once there is one. */
    fun size(item: Item, aspect: Double?): Pair<Double, Double> = when {
        aspect != null && aspect > 0 -> if (aspect >= 1) 128.0 to max(56.0, 128 / aspect) else max(56.0, 128 * aspect) to 128.0
        item.group == "text" -> 132.0 to 92.0
        else -> 94.0 to 114.0
    }

    // Time

    /** True while nothing but the slow turning is going on. */
    val resting get() = phase == Phase.HOLD && progress < 0 && !calling && open == null && finger == null &&
        arrivals.all { p -> p.tiles.all { it.along >= 1 } } && tiles.all { it.late <= 0 && it.pose.opacity > 0.98 }

    fun step(dt: Double) {
        time += dt
        val steady = finger != null || open != null || reading
        drift += ((if (steady) 0.0 else 1.0) - drift) * (1 - exp(-dt * 6))
        if (!calm) spin += dt * 0.11 * drift

        val goal = if (phase == Phase.HOLD || answer == Answer.NO) 0.0 else 1.0
        var rest = 0; var gone = 0; var n = 0
        piles.forEachIndexed { g, pile ->
            val fan = pile.key == open; val size = pile.tiles.size
            pile.tiles.forEachIndexed { j, t ->
                val k = n++
                if (phase == Phase.FLIGHT) {
                    if (calm) t.along = goal
                    else if (t.hold > 0) t.hold -= dt
                    else if (goal > t.along) t.along = min(1.0, t.along + dt)
                    else if (goal < t.along) t.along = max(0.0, t.along - dt / 0.95)
                } else t.along = goal
                if (t.along <= 0) rest++ else if (t.along >= 1) gone++
                t.shown = j < (if (fan) spread else 7) || (t.along > 0 && t.along < 1 && j < 40)
                val h = home(g, piles.size, j, size, fan).pose
                if (fan && t === focused) {
                    h.depth += 80
                    if (size > 1) { h.y -= 14; h.size *= 1.14; h.turn *= 0.3 }
                }
                if (t.late > 0) { t.late -= dt; return@forEachIndexed }
                val want = when {
                    t.along <= 0 -> h
                    t.along >= 1 -> Pose(cx, cy, 0.06, depth = 200.0, opacity = 0.0)
                    answer == Answer.NO -> spit(h, 1 - t.along, k)
                    else -> into(h, t.along)
                }
                val u = if (calm) 1.0 else 1 - exp(-dt * (if (t.along > 0) 26 else 9))
                t.pose = Pose(mix(t.pose.x, want.x, u), mix(t.pose.y, want.y, u), mix(t.pose.size, want.size, u), want.stretch,
                    mix(t.pose.turn, want.turn, u), want.depth, want.opacity)
            }
            val h = home(g, piles.size, 0, size, fan)
            val still = phase == Phase.HOLD && pile.tiles.all { it.along <= 0 && it.late <= 0 }
            pile.tag = Pose(h.x, h.y + 64 * h.pose.size + (if (fan) 44 else 22), depth = h.pose.depth + 20,
                opacity = pile.tag.opacity + ((if (still) 1.0 else 0.0) - pile.tag.opacity) * (if (calm) 1.0 else 1 - exp(-dt * 8)))
        }
        arrivals.forEachIndexed { g, pile ->
            pile.tiles.forEachIndexed { j, t ->
                if (calm) t.along = 1.0 else if (t.hold > 0) t.hold -= dt else t.along = min(1.0, t.along + dt / 0.95)
                t.shown = j < 7 || t.along < 1
                val b = berth(g, arrivals.size, j); val e = ease(t.along); val l = sin(t.along * PI); val i = g * 7 + j
                t.pose = if (t.along >= 1) b else Pose(mix(cx, b.x, e) + sin(i * 1.9) * l * 40, mix(cy, b.y, back(t.along)) - l * 70,
                    b.size * mix(0.06, 1.0, e), turn = b.turn + (1 - e) * (if (i % 2 == 1) 1 else -1) * 200, depth = 520.0 - j,
                    opacity = if (t.along <= 0) 0.0 else unitOf(t.along * 8))
            }
            val b = berth(g, arrivals.size, 0)
            pile.tag = Pose(b.x, b.y + 72 * b.size + 6, depth = 560.0, opacity = unitOf(pile.tag.opacity + (if (pile.tiles.all { it.along >= 1 }) dt * 5 else -1.0)))
        }

        val busy = !lost && (phase == Phase.FLIGHT && gone < n || calling || progress >= 0 && progress < 1)
        lit += ((if (lost) 0.34 + 0.12 * sin(time * 2.6) else 1.0) - lit) * (if (calm) 1.0 else 1 - exp(-dt * 5))
        flow += ((if (busy) 1.0 else if (phase == Phase.FLIGHT) 0.25 else 0.0) - flow) * (if (calm) 1.0 else 1 - exp(-dt * 3))
        lights.forEachIndexed { i, light ->
            val far = (26 + (i % 4) * 11) * unit; val a = time * (1.5 - (i % 4) * 0.22) + i * 2.4
            val on = if (phase == Phase.FLIGHT && answer == Answer.NONE && i < gone) 1.0 else 0.0
            light.opacity += (on - light.opacity) * (if (calm) 1.0 else 1 - exp(-dt * 4))
            light.x = cx + cos(a) * far * light.opacity
            light.y = cy + sin(a) * far * 0.72 * light.opacity
        }
        if (phase == Phase.FLIGHT && answer == Answer.NO && rest == n) { phase = Phase.HOLD; answer = Answer.NONE }
    }
}
