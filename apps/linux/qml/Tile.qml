import QtQuick

Item {
    id: tile
    property string path
    property string name
    property string group
    property string ext
    property url thumb
    property string words
    property bool shown: true
    property bool removable: true
    // Where it is in its journey: 0 resting, 1 inside the globe.
    property real p: 0
    property real hold: 0
    property real late: 0
    property bool placed: false
    property real px: 0
    property real py: 0
    property real size: 1
    property real stretch: 1
    property real turn: 0
    property real dim: 1
    signal removed()
    property bool focused: false
    signal tapped()

    readonly property bool picture: image.status === Image.Ready
    readonly property real aspect: picture ? image.implicitWidth / Math.max(1, image.implicitHeight) : 1
    width: picture ? (aspect >= 1 ? 128 : Math.max(56, 128 * aspect)) : group === "text" ? 132 : 94
    height: picture ? (aspect >= 1 ? Math.max(56, 128 / aspect) : 128) : group === "text" ? 92 : 114
    x: px - width / 2
    y: py - height / 2
    visible: shown && dim > .01
    opacity: dim
    transform: [
        Scale { origin.x: tile.width / 2; origin.y: tile.height / 2; xScale: tile.size * tile.stretch; yScale: tile.size / tile.stretch },
        Rotation { origin.x: tile.width / 2; origin.y: tile.height / 2; angle: tile.turn }
    ]

    function put(q, k) {
        if (!placed) { px = q.x; py = q.y; size = q.s; turn = q.r; placed = true }
        px += (q.x - px) * k; py += (q.y - py) * k; size += (q.s - size) * k; turn += (q.r - turn) * k
        stretch = q.sx || 1; dim = q.o; z = q.z
    }

    // A soft contact shadow in a few crisp steps.
    Repeater {
        model: 4
        Rectangle { required property int index; anchors.fill: parent; anchors.margins: -index * 2; anchors.topMargin: 2; anchors.bottomMargin: -4 - index * 2; radius: 12 + index * 2; color: "#1c000000"; antialiasing: true }
    }
    Rectangle { anchors.fill: parent; radius: 11; color: "#1f1a30"; border.width: 1; border.color: tile.focused ? "#b9a2ee" : "#45ffffff"; antialiasing: true }
    Image {
        id: image
        anchors.fill: parent; anchors.margins: 3
        source: tile.shown ? tile.thumb : ""
        sourceSize: Qt.size(384, 384)
        fillMode: Image.PreserveAspectFit
        asynchronous: true; autoTransform: true; smooth: true; mipmap: true; antialiasing: true
    }
    Column {
        visible: !tile.picture && tile.group !== "text"
        anchors.fill: parent; anchors.margins: 11
        Text { width: parent.width; height: parent.height - label.height; text: tile.ext; color: "#cdbcf7"; font.pixelSize: 21; font.weight: Font.Bold; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 12; textFormat: Text.PlainText }
        Text { id: label; width: parent.width; text: tile.name; color: "#f4f1fa"; font.pixelSize: 12; wrapMode: Text.WrapAnywhere; maximumLineCount: 2; elide: Text.ElideRight; textFormat: Text.PlainText }
    }
    Text { visible: tile.group === "text"; anchors.fill: parent; anchors.margins: 12; text: tile.words || tile.name; color: "#f4f1fa"; font.pixelSize: 13; wrapMode: Text.Wrap; elide: Text.ElideRight; textFormat: Text.PlainText }
    Rectangle { x: 11; width: parent.width - 22; y: 0; height: 1; color: "#55ffffff"; antialiasing: true }

    HoverHandler { id: over; cursorShape: tile.p <= 0 || !tile.removable ? Qt.PointingHandCursor : Qt.ArrowCursor }
    TapHandler { onTapped: p => { if (!cross.hovered) tile.tapped() } }
    Rectangle {
        visible: tile.removable && tile.focused && tile.p <= 0
        width: 28; height: 28; radius: 14; x: parent.width - 19; y: -9
        color: cross.hovered ? "#4a4258" : "#2b2634"; border.width: 1; border.color: "#4dffffff"
        Text { anchors.centerIn: parent; text: "✕"; color: "#ffffff"; font.pixelSize: 12 }
        HoverHandler { id: cross; margin: 6; cursorShape: Qt.PointingHandCursor }
        TapHandler { margin: 6; gesturePolicy: TapHandler.ReleaseWithinBounds; onTapped: tile.removed() }
    }
}
