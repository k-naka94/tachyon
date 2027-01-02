import QtQuick

// The code an iPhone scans, drawn around a black hole. Its squares touch, because
// cameras read those more reliably than round dots. It stays dark on light, keeps its
// three corner marks, and has enough spare squares to lose the ones under the globe.
Rectangle {
    id: paper
    property var rows: []
    readonly property int count: rows.length
    width: 300; height: width; radius: 22
    color: "#f4effd"
    border.width: 1; border.color: "#ffffff"
    Canvas {
        anchors.fill: parent
        property var rows: paper.rows
        onRowsChanged: requestPaint()
        onPaint: {
            const c = getContext("2d"), n = paper.count
            c.reset()
            if (!n) return
            const d = width / (n + 7), edge = d * 3.5, mid = width / 2, hole = d * 5.6
            const ink = c.createRadialGradient(mid, mid, hole, mid, mid, width * .62)
            ink.addColorStop(0, "#6a35cf"); ink.addColorStop(.45, "#43208c"); ink.addColorStop(1, "#1d0d45")
            c.fillStyle = ink
            const eye = (x, y) => x < 7 && y < 7 || x >= n - 7 && y < 7 || x < 7 && y >= n - 7
            for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
                if (rows[y][x] !== "1" || eye(x, y)) continue
                const px = edge + (x + .5) * d, py = edge + (y + .5) * d
                if (Math.hypot(px - mid, py - mid) < hole) continue
                c.beginPath(); c.roundedRect(px - d * .51, py - d * .51, d * 1.02, d * 1.02, d * .2, d * .2); c.fill()
            }
            // The corner marks: small black holes with their own ring.
            for (const [x, y] of [[0, 0], [n - 7, 0], [0, n - 7]]) {
                const px = edge + x * d, py = edge + y * d
                c.strokeStyle = "#34176f"; c.lineWidth = d
                c.beginPath(); c.roundedRect(px + d / 2, py + d / 2, d * 6, d * 6, d * 1.5, d * 1.5); c.stroke()
                c.fillStyle = "#12072e"
                c.beginPath(); c.roundedRect(px + d * 2, py + d * 2, d * 3, d * 3, d * 1.2, d * 1.2); c.fill()
            }
            // The globe in the middle.
            const r = d * 3.2
            c.save(); c.translate(mid, mid); c.rotate(-.18)
            for (const [wide, line, shade] of [[1.62, .5, "#c9b3f6"], [1.5, .34, "#9468e6"], [1.36, .3, "#6a35cf"]]) {
                c.strokeStyle = shade; c.lineWidth = d * line
                c.beginPath(); c.ellipse(-r * wide, -r * wide * .36, r * wide * 2, r * wide * .72); c.stroke()
            }
            c.fillStyle = "#07030f"; c.beginPath(); c.arc(0, 0, r, 0, 2 * Math.PI); c.fill()
            c.strokeStyle = "#8a58e6"; c.lineWidth = d * .55; c.beginPath(); c.arc(0, 0, r, 0, 2 * Math.PI); c.stroke()
            // The near side of the ring passes in front.
            for (const [wide, line, shade] of [[1.62, .5, "#c9b3f6"], [1.5, .34, "#a57df0"], [1.36, .3, "#7a45dd"]]) {
                c.strokeStyle = shade; c.lineWidth = d * line
                c.beginPath()
                for (let a = 0; a <= 32; a++) { const t = Math.PI * a / 32, x = Math.cos(t) * r * wide, y = Math.sin(t) * r * wide * .36; a ? c.lineTo(x, y) : c.moveTo(x, y) }
                c.stroke()
            }
            c.restore()
        }
    }
}
