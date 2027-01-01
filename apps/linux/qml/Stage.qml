import QtQuick

// The globe and everything that moves around it.
Item {
    id: stage
    property bool frosted: false
    property bool lively: true
    property bool still: false
    property string phase: "hold"      // hold, flight
    property string answer: ""         // "", yes, no
    property string why: ""
    property real progress: -1
    property bool lost: false          // the connection dropped; the globe dims and breathes
    property bool calling: false       // someone is offering us something
    property int count: 0
    property string summary: ""
    property int arrivedCount: 0
    property string hot: ""            // the pile that is fanned out
    property int focused: -1           // the file in it that a click would open
    signal picked(int index, bool mine)
    signal settled()                   // everything flew back, or everything is through

    readonly property real unit: Math.max(.62, Math.min(1.5, Math.min(width / 960, height / 640)))
    readonly property real cx: width / 2
    readonly property real cy: height * .47
    property real t: 6
    property real spin: .6
    property real flow: 0
    property real owed: 0
    property var piles: []
    property var arrivals: []
    property var more: ({})            // files past the number worth drawing, by kind
    readonly property int most: 240

    property real drift: 1
    property bool reading: false       // the big preview is open
    HoverHandler { id: near }

    ListModel { id: items }
    ListModel { id: arrived }

    function clamp(v, a, b) { return Math.min(b === undefined ? 1 : b, Math.max(a || 0, v)) }
    function mix(a, b, u) { return a + (b - a) * u }
    function ease(u) { return 1 - Math.pow(1 - u, 3) }
    function smooth(u) { return u * u * (3 - 2 * u) }
    function back(u) { const c = 1.9; return 1 + (c + 1) * Math.pow(u - 1, 3) + c * Math.pow(u - 1, 2) }

    function named(kind, n) {
        const one = { photo: "photo", video: "video", text: "note", folder: "folder", other: "file" }[kind]
        return n + " " + (one || kind + " file") + (n === 1 ? "" : "s")
    }
    function gather(model, extra) {
        const order = [], by = {}
        for (let i = 0; i < model.count; i++) {
            const k = model.get(i).group
            if (!by[k]) { by[k] = { key: k, list: [], total: 0 }; order.push(by[k]) }
            by[k].list.push(i); by[k].total++
        }
        for (const k in extra) if (by[k]) by[k].total += extra[k].length
        for (const g of order) g.label = named(g.key, g.total)
        return order
    }
    function refresh() {
        piles = gather(items, more)
        focused = -1
        count = piles.reduce((n, g) => n + g.total, 0)
        summary = piles.map(g => g.label).join(", ")
        arrivals = gather(arrived, {})
    }
    function paths() {
        const out = []
        for (let i = 0; i < items.count; i++) out.push(items.get(i).path)
        for (const k in more) for (const p of more[k]) out.push(p)
        return out
    }
    function add(list, from) {
        if (phase === "flight") return false
        const have = {}
        for (const p of paths()) have[p] = true
        let k = 0
        for (const it of list) {
            if (have[it.path]) continue
            have[it.path] = true
            if (items.count >= most) { (more[it.group] = more[it.group] || []).push(it.path); continue }
            items.append({ path: it.path, name: it.name, group: it.group, ext: it.ext, thumb: String(it.thumb), words: it.text || "" })
            const tile = tiles.itemAt(items.count - 1)
            tile.px = from ? from.x : cx; tile.py = from ? from.y : height
            tile.size = .4; tile.turn = (k % 2 ? 1 : -1) * 35; tile.placed = true; tile.late = Math.min(1, k++ * .05)
        }
        refresh()
        return true
    }
    // For the big preview: the files in the order they are piled, and changes to one of them.
    function order(mine) { return (mine ? piles : arrivals).reduce((all, g) => all.concat(g.list), []) }
    function item(i, mine) { const m = (mine ? items : arrived).get(i); return m ? { path: m.path, name: m.name, group: m.group, ext: m.ext, thumb: m.thumb } : null }
    function spot(i, mine) { const m = (mine ? tiles : landed).itemAt(i); return m ? Qt.point(m.px, m.py) : Qt.point(cx, cy) }
    function drop(i) { if (phase === "hold" && i < items.count) { items.remove(i); refresh() } }
    function swap(i, it) {
        if (phase !== "hold" || i >= items.count) return false
        if (paths().includes(it.path)) return false
        items.set(i, { path: it.path, name: it.name, group: it.group, ext: it.ext, thumb: String(it.thumb), words: it.text || "" })
        refresh()
        return true
    }
    function clear() { items.clear(); more = ({}); answer = ""; progress = -1; phase = "hold"; refresh() }
    function send() {
        answer = ""; why = ""; hot = ""; phase = "flight"
        piles.forEach((g, gi) => g.list.forEach((i, j) => { const m = tiles.itemAt(i); m.p = 0; m.hold = gi * .32 + Math.min(j, 12) * .09 }))
    }
    function reply(yes, text) {
        if (phase !== "flight" || answer === "no") return
        answer = yes ? "yes" : "no"; why = text || ""
        if (!yes) { let k = 0; piles.forEach(g => g.list.forEach(i => tiles.itemAt(i).hold = Math.min(k++, 24) * .05)) }
    }
    function arrive(list) {
        arrived.clear()
        for (const it of list.slice(0, 60)) arrived.append({ path: it.path, name: it.name, group: it.group, ext: it.ext, thumb: String(it.thumb), words: "" })
        refresh()
        for (let i = 0; i < arrived.count; i++) landed.itemAt(i).hold = .1 + Math.min(i, 24) * .07
    }
    function forget() { arrived.clear(); refresh() }

    // ---- pointing ----
    // Worked out from where the pointer is, not from which card is under it. Cards move as a pile
    // opens, so asking the cards would make the pile open and close under a pointer that holds still.
    property real dwell: 0
    property string next: ""
    function gap(m) { const n = Math.min(m, 10); return n < 2 ? 0 : Math.min(92, (Math.min(width - 190, 720)) / (n - 1)) }
    function inside(p, h, halfW, up, down) { return Math.abs(p.x - h.cx) < halfW && p.y > h.cy - up && p.y < h.cy + down }
    function point(dt) {
        if (phase !== "hold" || reading || !near.hovered) {
            dwell = hot ? dwell + dt : 0
            if (phase !== "hold" || !reading && dwell > .35) { hot = ""; dwell = 0 }
            if (!hot) focused = -1
            return
        }
        const p = near.point.position, at = piles.findIndex(g => g.key === hot)
        if (at >= 0) {
            const g = piles[at], m = g.list.length, open = home(at, piles.length, 0, m, hot), shut = home(at, piles.length, 0, m, "-")
            const wide = (Math.min(m, 10) - 1) * gap(m) / 2 * open.s + 96
            if (inside(p, open, wide, 130, 130) || inside(p, shut, 84, 84, 104)) {
                dwell = 0
                const j = m < 2 ? 0 : Math.round(clamp((p.x - open.cx) / (gap(m) * open.s) + (Math.min(m, 10) - 1) / 2, 0, Math.min(m, 10) - 1))
                // Needs a clear move to the next card, so it never flickers between two.
                const old = g.list.indexOf(focused), c = old < 0 ? 9 : Math.abs((p.x - open.cx) / (Math.max(1, gap(m)) * open.s) + (Math.min(m, 10) - 1) / 2 - old)
                if (old < 0 || j !== old && c > .6) focused = g.list[j]
                return
            }
            dwell += dt
            if (dwell < .35) return
            hot = ""; focused = -1; dwell = 0
        }
        const over = piles.findIndex((g, i) => inside(p, home(i, piles.length, 0, g.list.length, "-"), 74, 74, 78))
        const key = over < 0 ? "" : piles[over].key
        if (key !== next) { next = key; dwell = 0 }
        else if (key) { dwell += dt; if (dwell > .09) { hot = key; focused = piles[over].list[0]; dwell = 0; next = "" } }
    }

    // ---- poses ----
    function home(gi, gn, j, m, key) {
        const R = Math.min((gn === 1 ? 300 : 346) * unit, width / 2 - 84), flat = Math.min(.5, (cy - 78) / R)
        const a = 2 * Math.PI * gi / gn + spin, z = Math.sin(a), fan = hot === key && m > 1
        const s = ((gn > 6 ? .72 : .9) + .13 * z) * mix(.8, 1, clamp((unit - .62) / .38))
        let x = 0, y = 0, r = 0
        if (fan) { const n = Math.min(m, 10), c = Math.min(j, 9) - (n - 1) / 2; x = c * gap(m); y = c * c * 2 - 16; r = c * Math.min(4, 20 / n) }
        else if (j) { const q = Math.min(j, 5), d = j % 2 ? 1 : -1; x = d * (5 + q * 4.5); y = -q * 2.5; r = d * (2.5 + q * 2.6) }
        const lim = fan ? Math.min(width / 2 - 80, (Math.min(m, 10) - 1) * gap(m) / 2 + 20) : 0
        const px = clamp(cx + Math.cos(a) * R, 72 + lim, width - 72 - lim), py = clamp(cy + z * R * flat - 18 + Math.sin(t * .8 + gi * 2) * 4, 72, height - 96)
        return { cx: px, cy: py, x: px + x * s, y: py + y * s, r: r + Math.cos(a) * (fan ? 0 : 4), s: fan ? s * 1.04 : s, z: (fan ? 600 : 200) + z * 90 - j, o: 1 }
    }
    function into(h, u) {
        // A short lean back, then one fast pull straight to the globe, stretching on the way.
        const lean = Math.sin(clamp(u / .28) * Math.PI) * .07, k = Math.pow(clamp((u - .14) / .86), 2.6), d = 1 + lean - k
        const x0 = h.x - cx, y0 = h.y - cy, a = k * .5, x = x0 * Math.cos(a) - y0 * Math.sin(a), y = x0 * Math.sin(a) + y0 * Math.cos(a)
        const pull = Math.sin(clamp(k * 1.05) * Math.PI), near = clamp((1 - d - .35) / .65)
        return { x: cx + x * d, y: cy + y * d, s: h.s * mix(1, .05, Math.pow(near, 1.2)), sx: Math.abs(x) > Math.abs(y) ? 1 + pull * .55 : 1 / (1 + pull * .55), r: h.r * (1 - k), z: 300, o: clamp((1 - u) * 9) }
    }
    function spit(h, u, i) {
        const e = back(u), l = Math.sin(u * Math.PI)
        return { x: mix(cx, h.x, e) + Math.sin(i * 2.4) * l * 46, y: mix(cy, h.y, e) - l * (110 + (i % 4) * 26) * unit, s: h.s * mix(.07, 1, ease(clamp(u * 1.5))), r: h.r + (1 - u) * (1 - u) * (i % 2 ? 1 : -1) * 300, z: 420 - i, o: clamp(u * 10) }
    }
    function berth(gi, gn, j, m) {
        const step = Math.min(150 * unit, (width - 120) / gn), q = Math.min(j, 5), d = j % 2 ? 1 : -1, k = j ? 1 : 0
        return { x: cx + (gi - (gn - 1) / 2) * step + k * d * (3 + q * 3.5), y: height - 122 * Math.min(1, unit) - k * q * 2, r: k * d * (2.5 + q * 2.6), s: .84 * Math.min(1, unit + .1), z: 500 - j, o: 1 }
    }

    function step(dt) {
        t += dt
        point(dt)
        // Piles drift on their own, and hold still while the pointer is near so they are easy to click.
        drift += ((near.hovered || hot || reading ? 0 : 1) - drift) * (1 - Math.exp(-dt * 6))
        if (!still) spin += dt * .11 * drift
        const goal = phase === "hold" ? 0 : answer === "no" ? 0 : 1
        let home_ = 0, gone = 0, n = 0
        piles.forEach((g, gi) => {
            g.list.forEach((i, j) => {
                const m = tiles.itemAt(i); if (!m) return
                const k = n++
                if (phase === "flight") {
                    if (still) m.p = goal
                    else if (m.hold > 0) m.hold -= dt
                    else if (goal > m.p) m.p = Math.min(1, m.p + dt)
                    else m.p = Math.max(0, m.p - dt / .95)
                } else m.p = goal
                if (m.p <= 0) home_++; else if (m.p >= 1) gone++
                m.shown = j < (hot === g.key ? 10 : 7) || (m.p > 0 && m.p < 1 && j < 40)
                const h = home(gi, piles.length, j, g.list.length, g.key)
                if (i === focused && hot === g.key) { h.z += 80; if (g.list.length > 1) { h.y -= 14; h.s *= 1.14; h.r *= .3 } }
                const q = m.p <= 0 ? h : m.p >= 1 ? { x: cx, y: cy, s: .06, r: 0, z: 200, o: 0 } : answer === "no" ? spit(h, 1 - m.p, k) : into(h, m.p)
                if (m.late > 0) m.late -= dt
                else m.put(q, still ? 1 : 1 - Math.exp(-dt * (m.p > 0 ? 26 : 9)))
            })
            const c = chips.itemAt(gi), h = home(gi, piles.length, 0, g.list.length, g.key), first = tiles.itemAt(g.list[0])
            if (c && first) {
                const rest = g.list.every(i => { const m = tiles.itemAt(i); return m && m.p <= 0 && m.late <= 0 })
                c.opacity += ((rest && phase === "hold" ? 1 : 0) - c.opacity) * (still ? 1 : 1 - Math.exp(-dt * 8))
                c.px = h.cx; c.py = h.cy + 64 * h.s + (hot === g.key ? 44 : 22); c.z = h.z + 20
            }
        })
        arrivals.forEach((g, gi) => {
            g.list.forEach((i, j) => {
                const m = landed.itemAt(i); if (!m) return
                if (still) m.p = 1
                else if (m.hold > 0) m.hold -= dt
                else m.p = Math.min(1, m.p + dt / .95)
                m.shown = j < 7 || m.p < 1
                const b = berth(gi, arrivals.length, j, g.list.length), e = ease(m.p), l = Math.sin(m.p * Math.PI)
                m.put(m.p >= 1 ? b : { x: mix(cx, b.x, e) + Math.sin(i * 1.9) * l * 40, y: mix(cy, b.y, back(m.p)) - l * 70, s: b.s * mix(.06, 1, e), r: b.r + (1 - e) * (i % 2 ? 1 : -1) * 200, z: 520 - j, o: m.p <= 0 ? 0 : clamp(m.p * 8) }, 1)
            })
            const c = landedChips.itemAt(gi), b = berth(gi, arrivals.length, 0, 1)
            if (c) { c.px = b.x; c.py = b.y + 72 * b.s + 6; c.z = 560; c.opacity = clamp(c.opacity + (g.list.every(i => landed.itemAt(i) && landed.itemAt(i).p >= 1) ? dt * 5 : -1)) }
        })
        const busy = !lost && (phase === "flight" && gone < n || calling || progress >= 0 && progress < 1)
        dim += ((lost ? .34 + .12 * Math.sin(t * 2.6) : 1) - dim) * (still ? 1 : 1 - Math.exp(-dt * 5))
        flow += ((busy ? 1 : phase === "flight" ? .25 : 0) - flow) * (still ? 1 : 1 - Math.exp(-dt * 3))
        for (let i = 0; i < lights.count; i++) {
            const L = lights.itemAt(i), rad = (26 + (i % 4) * 11) * unit, a = t * (1.5 - (i % 4) * .22) + i * 2.4
            const on = phase === "flight" && answer === "" && i < gone ? 1 : 0
            L.lit += (on - L.lit) * (still ? 1 : 1 - Math.exp(-dt * 4))
            L.x = cx + Math.cos(a) * rad * L.lit; L.y = cy + Math.sin(a) * rad * .72 * L.lit
        }
        if (phase === "flight" && answer === "no" && home_ === n) { phase = "hold"; answer = ""; settled() }
    }
    function finish() { clear(); settled() }

    FrameAnimation {
        running: stage.visible && stage.lively
        onTriggered: {
            stage.owed += Math.min(.1, frameTime)
            // Full speed while things move, and about 60 a second while it only turns.
            const moving = stage.phase === "flight" || stage.progress >= 0 || stage.arrivedMoving || stage.hot || stage.calling
            if (!moving && stage.owed < .0145) return
            const dt = Math.min(.05, stage.owed); stage.owed = 0
            stage.step(dt); stage.judge(frameTime)
        }
    }
    Timer { interval: 100; repeat: true; running: stage.visible && !stage.lively; onTriggered: stage.step(.05) }
    readonly property bool arrivedMoving: arrived.count > 0 && settle.running
    Timer { id: settle; interval: 4000 }
    onArrivalsChanged: if (arrived.count) settle.restart()

    // Lowers the globe's detail on graphics that can't keep up, and never on those that can.
    property real detail: 1
    property real pace: .016
    property real dim: 1
    property int judged: 0
    function judge(dt) {
        if (dt > .25) return           // the window was hidden, not slow
        pace += (dt - pace) * .08
        if (++judged > 40 && pace > .034 && detail > .4) { detail *= .75; judged = 0; pace = .016 }
    }

    ShaderEffect {
        id: globe
        anchors.fill: parent
        property real t: stage.t
        property real flow: stage.flow
        property real lit: stage.dim
        property real lens: .6
        property real hawk: .6
        property real radius: (92 + stage.flow * 3) * stage.unit
        property real ratio: Screen.devicePixelRatio * stage.detail
        property real progress: stage.progress
        property real grainy: 1
        property size size: Qt.size(width, height)
        property point center: Qt.point(stage.cx, stage.cy)
        property vector4d tint: Qt.vector4d(.0296, .0296, .0328, stage.frosted ? .80 : .985)
        property color purple: "#5a2fb0"
        fragmentShader: "qrc:/globe.frag.qsb"
        layer.enabled: stage.detail < 1
        layer.smooth: true
        layer.textureSize: Qt.size(width * ratio, height * ratio)
    }
    Repeater {
        id: lights
        model: 16
        Item {
            property real lit: 0
            opacity: lit; visible: lit > .01; z: 150
            Rectangle { anchors.centerIn: parent; width: 13; height: 13; radius: 6.5; color: "#4a7c4ddb"; antialiasing: true }
            Rectangle { anchors.centerIn: parent; width: 6; height: 6; radius: 3; color: "#f6f1ff"; antialiasing: true }
        }
    }
    Repeater {
        id: tiles
        model: items
        Tile {
            required property int index
            required property var model
            path: model.path; name: model.name; group: model.group; ext: model.ext; thumb: model.thumb; words: model.words
            removable: stage.phase === "hold"
            focused: stage.focused === index
            onTapped: if (stage.phase === "hold") stage.picked(stage.focused >= 0 ? stage.focused : index, true)
            onRemoved: { const at = index; Qt.callLater(() => { items.remove(at); stage.refresh() }) }
        }
    }
    Repeater { id: chips; model: stage.piles; Chip { required property var modelData; text: modelData.label; opacity: 0 } }
    Repeater {
        id: landed
        model: arrived
        Tile {
            required property int index
            required property var model
            path: model.path; name: model.name; group: model.group; ext: model.ext; thumb: model.thumb
            removable: false; dim: 0
            onTapped: stage.picked(index, false)
        }
    }
    Repeater { id: landedChips; model: stage.arrivals; Chip { required property var modelData; text: modelData.label; opacity: 0 } }
}
