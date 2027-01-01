import QtQuick
import QtQuick.Templates as T

T.Button {
    id: b
    property bool main: false
    implicitWidth: Math.max(contentItem.implicitWidth + (main ? 44 : 34), 44)
    implicitHeight: 42
    opacity: enabled ? 1 : .45
    font.pixelSize: 15
    font.weight: main ? Font.DemiBold : Font.Medium
    HoverHandler { cursorShape: Qt.PointingHandCursor }
    contentItem: Text {
        text: b.text
        font: b.font
        color: b.main ? "#141118" : "#eeebf5"
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
    }
    background: Rectangle {
        radius: 10
        color: b.main ? (b.down ? "#cfc8dd" : b.hovered ? "#ffffff" : "#ece8f3")
                      : (b.down ? "#12ffffff" : b.hovered ? "#2cffffff" : "#1bffffff")
        border.width: 1
        border.color: b.main ? "#ffffff" : "#24ffffff"
        Rectangle { x: 9; width: parent.width - 18; y: 1; height: 1; color: b.main ? "#ffffff" : "#3cffffff" }
        Rectangle { anchors.fill: parent; anchors.margins: -3; radius: 13; color: "transparent"; border.width: 2; border.color: "#b9a2ee"; visible: b.visualFocus }
    }
}
