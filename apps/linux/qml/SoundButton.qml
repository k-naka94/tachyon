import QtQuick

// A small speaker in the corner: lit when sounds are on, struck through when they are off.
Item {
    id: b
    width: 40; height: 40
    Accessible.role: Accessible.CheckBox
    Accessible.name: "Sounds"
    Accessible.checked: sound.on
    Rectangle { anchors.fill: parent; radius: 20; color: over.hovered ? "#2cffffff" : "#14ffffff"; border.width: 1; border.color: "#24ffffff" }
    Canvas {
        id: drawing
        anchors.centerIn: parent; width: 22; height: 22
        readonly property bool lit: sound.on
        onLitChanged: requestPaint()
        onPaint: {
            const c = getContext("2d"); c.reset()
            c.strokeStyle = c.fillStyle = lit ? "#e9e1fb" : "#8d869c"; c.lineWidth = 1.7; c.lineCap = "round"; c.lineJoin = "round"
            c.beginPath(); c.moveTo(3, 8.5); c.lineTo(6.5, 8.5); c.lineTo(11, 4.5); c.lineTo(11, 17.5); c.lineTo(6.5, 13.5); c.lineTo(3, 13.5); c.closePath(); c.fill(); c.stroke()
            c.beginPath()
            if (lit) { c.arc(11, 11, 4.3, -.75, .75); c.moveTo(11 + 8 * Math.cos(-.8), 11 + 8 * Math.sin(-.8)); c.arc(11, 11, 8, -.8, .8) }
            else { c.moveTo(14.5, 8.5); c.lineTo(19.5, 13.5); c.moveTo(19.5, 8.5); c.lineTo(14.5, 13.5) }
            c.stroke()
        }
    }
    HoverHandler { id: over; cursorShape: Qt.PointingHandCursor }
    TapHandler { onTapped: sound.on = !sound.on }
}
