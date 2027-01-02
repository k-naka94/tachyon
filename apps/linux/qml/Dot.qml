import QtQuick

// A phone's own color, the same one its screen wears. Computers have none, so they get Tachyon's purple.
// Filled when the device is there, and only a ring when it isn't.
Rectangle {
    property var device: ({})
    readonly property color own: device.tint ? device.tint : "#a98be8"
    width: 14; height: 14; radius: width / 2
    color: device.near ? own : "transparent"
    border.width: 2; border.color: device.near ? own : Qt.alpha(own, .55)
}
