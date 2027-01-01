import QtQuick

// A big look at one file, with its details. Only reads the file; nothing here opens or runs it.
Item {
    id: view
    property var item: null            // what the tile holds
    property var info: ({})            // what the disk says
    property bool mine: true           // ours to send, so it can be removed or swapped
    property int at: 0
    property int of: 1
    property point from: Qt.point(width / 2, height / 2)
    property bool open: false
    property real u: 0
    signal closed()
    signal step(int by)
    signal removed()
    signal swapped()
    signal located()

    visible: u > .001
    onOpenChanged: u = open ? 1 : 0
    Behavior on u { NumberAnimation { duration: 240; easing.type: view.open ? Easing.OutCubic : Easing.InCubic } }

    readonly property real roomW: Math.min(width - 150, 1180)
    readonly property real roomH: height - 196
    readonly property bool picture: photo.status === Image.Ready
    // As large as fits, but never so large that a small picture turns to mush.
    readonly property size real: info.size && info.size.width > 0 ? info.size : Qt.size(600, 600)
    readonly property real fit: Math.min(roomW / real.width, roomH / real.height, 1.5)
    readonly property bool written: !!info.text && !picture

    Rectangle { anchors.fill: parent; color: "#050408"; opacity: .72 * view.u }
    MouseArea { anchors.fill: parent; hoverEnabled: true; onClicked: view.closed(); onWheel: w => w.accepted = true }

    Card {
        id: card
        width: Math.max(560, view.picture ? photo.width + 24 : view.written ? Math.min(760, view.roomW) : 560)
        height: body.height + foot.height + 24
        color: "#f6181322"
        opacity: Math.min(1, view.u * 2)
        scale: .18 + .82 * view.u
        x: (view.width - width) / 2 * view.u + (view.from.x - width / 2) * (1 - view.u)
        y: (view.height - height) / 2 * view.u + (view.from.y - height / 2) * (1 - view.u)

        Rectangle {
            id: body
            x: 12; y: 12; width: parent.width - 24; radius: 9
            height: view.picture ? Math.max(120, photo.height) : view.written ? Math.min(view.roomH, Math.max(160, words.implicitHeight + 36)) : 250
            color: view.picture ? "#0b090f" : "#120e1b"
            clip: true
            Image {
                id: photo
                anchors.centerIn: parent
                width: view.real.width * view.fit; height: view.real.height * view.fit
                source: view.item ? view.info.thumb || view.item.thumb || "" : ""
                sourceSize: Qt.size(2400, 2400)
                fillMode: Image.PreserveAspectFit
                asynchronous: true; autoTransform: true; smooth: true; mipmap: true
            }
            Image {
                id: icon
                anchors.centerIn: parent; width: 168; height: 168
                visible: !view.picture && !view.written && status === Image.Ready
                source: view.info.icon ? "image://files/" + view.info.icon : ""
                sourceSize: Qt.size(168 * Screen.devicePixelRatio, 168 * Screen.devicePixelRatio)
                fillMode: Image.PreserveAspectFit; smooth: true
            }
            Text {
                anchors.centerIn: parent; visible: !view.picture && !view.written && !icon.visible && photo.status !== Image.Loading
                text: view.item ? view.item.ext : ""; color: "#cdbcf7"; font.pixelSize: 54; font.weight: Font.Bold; textFormat: Text.PlainText
            }
            Flickable {
                anchors.fill: parent; visible: view.written
                contentWidth: width; contentHeight: words.implicitHeight + 36; boundsBehavior: Flickable.StopAtBounds
                Text { id: words; x: 18; y: 18; width: body.width - 36; text: view.info.text || ""; color: "#e9e4f4"; font.pixelSize: 14; lineHeight: 1.3; wrapMode: Text.WrapAtWordBoundaryOrAnywhere; textFormat: Text.PlainText }
            }
        }
        Item {
            id: foot
            x: 12; y: body.y + body.height; width: parent.width - 24; height: 84
            Column {
                anchors.left: parent.left; anchors.leftMargin: 8; anchors.right: actions.left; anchors.rightMargin: 16; anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: 3
                spacing: 5
                Text { width: parent.width; elide: Text.ElideMiddle; text: view.item ? view.item.name : ""; color: "#ffffff"; font.pixelSize: 17; font.weight: Font.DemiBold; textFormat: Text.PlainText }
                Text { width: parent.width; elide: Text.ElideRight; text: view.info.line || ""; color: "#cfc8dd"; font.pixelSize: 13; textFormat: Text.PlainText }
                Text { width: parent.width; elide: Text.ElideMiddle; text: view.info.place || ""; color: "#a9a1ba"; font.pixelSize: 13; textFormat: Text.PlainText }
            }
            Row {
                id: actions
                anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: 3; spacing: 8
                PushButton { visible: view.mine; text: "Remove"; onClicked: view.removed() }
                PushButton { visible: view.mine; main: true; text: "Swap"; onClicked: view.swapped() }
                PushButton { visible: !view.mine; text: "Show in folder"; onClicked: view.located() }
            }
        }
    }
    component Round: Rectangle {
        id: round
        property string glyph
        property string label
        signal hit()
        width: 44; height: 44; radius: 22; opacity: view.u
        color: press.containsMouse ? "#f0453a5e" : "#e6241d33"; border.width: 1; border.color: "#40ffffff"
        Accessible.role: Accessible.Button; Accessible.name: label
        Text { anchors.centerIn: parent; text: round.glyph; color: "#ffffff"; font.pixelSize: 18 }
        MouseArea { id: press; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: round.hit() }
    }
    Round { glyph: "‹"; label: "Previous"; visible: view.of > 1; x: 16; anchors.verticalCenter: parent.verticalCenter; onHit: view.step(-1) }
    Round { glyph: "›"; label: "Next"; visible: view.of > 1; anchors.right: parent.right; anchors.rightMargin: 16; anchors.verticalCenter: parent.verticalCenter; onHit: view.step(1) }
    Round { glyph: "✕"; label: "Close"; anchors.right: parent.right; anchors.rightMargin: 16; y: 16; onHit: view.closed() }
    Text { visible: view.of > 1; opacity: view.u; anchors.horizontalCenter: parent.horizontalCenter; y: 20; text: (view.at + 1) + " of " + view.of; color: "#d5cee2"; font.pixelSize: 14 }
}
