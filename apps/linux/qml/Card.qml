import QtQuick

// A flat sheet of dark glass. No gradients, so there is nothing to band.
Rectangle {
    radius: 18
    color: "#f01c1628"
    border.width: 1
    border.color: "#30ffffff"
    Rectangle { x: 18; y: 1; width: parent.width - 36; height: 1; color: "#40ffffff" }
    // Keeps clicks on the card from reaching what is behind it.
    MouseArea { anchors.fill: parent; z: -1; hoverEnabled: true; acceptedButtons: Qt.AllButtons; onWheel: w => w.accepted = true }
}
