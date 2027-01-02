import QtQuick

// Choosing a folder. The desktop's own dialog hides files while it looks for a folder, which makes a
// full folder look empty. Here they show, dimmed.
Card {
    id: card
    property bool swapping: false
    property string at: ""
    property var places: []
    property var inside: ({})
    signal chosen(string path)
    signal closed()
    function open(path, swap) { swapping = !!swap; places = link.places(); go(path || at || link.downloads()); visible = true }
    function go(path) { const now = link.inside(path); if (!now.path) return; at = now.path; inside = now; things.positionViewAtBeginning() }
    width: 620; height: Math.min(520, parent.height - 24)

    Column {
        x: 22; y: 20; width: 130; spacing: 4
        Text { text: card.swapping ? "Swap for" : "Add a folder"; color: "#ffffff"; font.pixelSize: 19; font.weight: Font.DemiBold; bottomPadding: 12 }
        Repeater {
            model: card.places
            Rectangle {
                required property var modelData
                readonly property bool here: modelData.path === card.at
                width: 130; height: 36; radius: 9; color: here ? "#2cffffff" : spot.containsMouse ? "#16ffffff" : "transparent"
                Text { anchors.verticalCenter: parent.verticalCenter; x: 12; width: parent.width - 20; elide: Text.ElideRight; text: modelData.name; color: parent.here ? "#ffffff" : "#cfc8dd"; font.pixelSize: 14; textFormat: Text.PlainText }
                MouseArea { id: spot; objectName: "place " + modelData.name; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.go(modelData.path) }
            }
        }
    }
    Row {
        id: way
        x: 170; y: 16; spacing: 12
        PushButton { objectName: "up"; text: "‹"; font.pixelSize: 20; implicitHeight: 36; enabled: !!card.inside.up; onClicked: card.go(card.inside.up) }
        Text { anchors.verticalCenter: parent.verticalCenter; width: 370; elide: Text.ElideMiddle; text: card.inside.name || ""; color: "#ffffff"; font.pixelSize: 16; font.weight: Font.DemiBold; textFormat: Text.PlainText }
    }
    Rectangle {
        x: 170; y: 62; width: parent.width - 192; height: parent.height - 136; radius: 12; color: "#26000000"; border.width: 1; border.color: "#1affffff"
        ListView {
            id: things
            anchors.fill: parent; anchors.margins: 6; clip: true; boundsBehavior: Flickable.StopAtBounds
            model: card.inside.items || []
            delegate: Rectangle {
                required property var modelData
                width: ListView.view.width; height: 36; radius: 8; color: modelData.folder && over.containsMouse ? "#1effffff" : "transparent"
                // A small folder or page, drawn so it looks the same on every desktop.
                Item {
                    x: 12; anchors.verticalCenter: parent.verticalCenter; width: 20; height: 16; opacity: modelData.folder ? 1 : .4
                    Rectangle { visible: modelData.folder; width: 9; height: 5; radius: 2; color: "#a57df0" }
                    Rectangle { visible: modelData.folder; y: 2; width: 20; height: 14; radius: 3; color: "#a57df0" }
                    Rectangle { visible: !modelData.folder; x: 4; width: 12; height: 16; radius: 2; color: "#cfc8dd" }
                }
                Text { x: 44; anchors.verticalCenter: parent.verticalCenter; width: parent.width - 56; elide: Text.ElideMiddle; text: modelData.name; color: modelData.folder ? "#f4f1fa" : "#7f788c"; font.pixelSize: 14; textFormat: Text.PlainText }
                MouseArea { id: over; objectName: "open " + modelData.name; anchors.fill: parent; enabled: modelData.folder; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.go(modelData.path) }
            }
        }
        Text { anchors.centerIn: parent; visible: !things.count; text: card.inside.closed ? "This folder can't be opened" : "This folder is empty"; color: "#9a92a9"; font.pixelSize: 14 }
    }
    Row {
        anchors.right: parent.right; anchors.rightMargin: 22; anchors.bottom: parent.bottom; anchors.bottomMargin: 18; spacing: 10
        PushButton { text: "Cancel"; onClicked: card.closed() }
        PushButton { objectName: "choose"; main: true; enabled: !card.inside.closed; width: Math.min(implicitWidth, 320); text: (card.swapping ? "Use “" : "Add “") + (card.inside.name || "") + "”"; onClicked: { card.closed(); card.chosen(card.at) } }
    }
}
