import QtQuick
import QtQuick.Templates as T

T.TextField {
    id: f
    implicitHeight: 42
    leftPadding: 13; rightPadding: 13
    verticalAlignment: TextInput.AlignVCenter
    font.pixelSize: 15
    color: "#f4f1fa"
    selectionColor: "#5a2fb0"
    selectedTextColor: "#ffffff"
    placeholderTextColor: "#9a92aa"
    selectByMouse: true
    background: Rectangle { radius: 10; color: "#70000000"; border.width: f.activeFocus ? 2 : 1; border.color: f.activeFocus ? "#b9a2ee" : "#30ffffff" }
    Text { x: 13; anchors.verticalCenter: parent.verticalCenter; visible: !f.text; text: f.placeholderText; color: f.placeholderTextColor; font: f.font }
}
