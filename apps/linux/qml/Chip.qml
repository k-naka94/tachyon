import QtQuick

Rectangle {
    property alias text: label.text
    property real px: -999
    property real py: -999
    width: label.implicitWidth + 22
    height: 26
    radius: 13
    x: px - width / 2
    y: py - height / 2
    color: "#e617121f"
    border.width: 1
    border.color: "#2bffffff"
    Text { id: label; anchors.centerIn: parent; color: "#efeaf9"; font.pixelSize: 13; font.weight: Font.DemiBold; textFormat: Text.PlainText }
}
