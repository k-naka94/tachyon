import QtQuick

Card {
    id: card
    property var others: []
    property string code: ""
    property string address: ""
    property string problem: ""
    property bool busy: false
    // The code an iPhone scans, one text per row, with 1 for dark.
    property var rows: []
    readonly property bool phone: rows.length > 0
    function endInvite() { if (phone) { rows = []; link.run({ do: "end_invite" }) } }
    signal closed()
    width: 440
    height: (phone ? scan : column).implicitHeight + 44

    Column {
        id: scan
        objectName: "scan"
        visible: card.phone
        x: 22; y: 22; width: parent.width - 44; spacing: 14
        Text { text: "Pair an iPhone"; color: "#ffffff"; font.pixelSize: 21; font.weight: Font.DemiBold }
        Text { width: parent.width; wrapMode: Text.Wrap; color: "#cfc8dd"; font.pixelSize: 14; lineHeight: 1.25; text: "Point the iPhone's camera at this code and open it in Safari. The iPhone has to be on the same network, with iOS 26.4 or newer." }
        Rectangle {
            id: paper
            // Whole pixels per square, so the code is perfectly sharp.
            readonly property int count: card.rows.length + 8
            readonly property real dot: Math.max(1, Math.floor(260 * Screen.devicePixelRatio / count)) / Screen.devicePixelRatio
            anchors.horizontalCenter: parent.horizontalCenter
            width: dot * count; height: width; radius: 10; color: "#ffffff"
            Canvas {
                anchors.fill: parent; anchors.margins: paper.dot * 4
                property var rows: card.rows
                onRowsChanged: requestPaint()
                onPaint: {
                    const c = getContext("2d"), d = paper.dot; c.clearRect(0, 0, width, height); c.fillStyle = "#0b0714"
                    rows.forEach((r, y) => { for (let x = 0; x < r.length; x++) if (r[x] === "1") c.fillRect(x * d, y * d, d, d) })
                }
            }
        }
        Text { width: parent.width; wrapMode: Text.Wrap; color: "#cfc8dd"; font.pixelSize: 13; lineHeight: 1.2; text: "Works for 15 minutes, for one iPhone. If it can't connect, allow UDP port 47810 in this computer's firewall." }
        Row {
            anchors.right: parent.right; spacing: 8
            PushButton { text: "Back"; onClicked: card.endInvite() }
            PushButton { text: "Close"; onClicked: card.closed() }
        }
    }

    Column {
        id: column
        visible: !card.phone
        x: 22; y: 22; width: parent.width - 44; spacing: 14
        Text { text: "Pair a device"; color: "#ffffff"; font.pixelSize: 21; font.weight: Font.DemiBold }
        Text { width: parent.width; wrapMode: Text.Wrap; color: "#cfc8dd"; font.pixelSize: 14; lineHeight: 1.25; text: "Show a code on one device and type it on the other. You only do this once." }

        Text { topPadding: 4; text: "Show a code here"; color: "#ffffff"; font.pixelSize: 15; font.weight: Font.DemiBold }
        Row {
            visible: !card.code; spacing: 8
            PushButton { text: "Show code"; onClicked: { card.problem = ""; link.run({ do: "show_code" }) } }
            PushButton { objectName: "iphone"; text: "iPhone"; onClicked: { card.problem = ""; link.run({ do: "invite_phone" }) } }
        }
        Column {
            visible: !!card.code; width: parent.width; spacing: 6
            Row {
                spacing: 14
                Text { text: card.code; color: "#ffffff"; font.pixelSize: 30; font.weight: Font.Bold; font.family: "monospace"; font.letterSpacing: 1 }
                PushButton { text: "Copy"; implicitHeight: 34; anchors.verticalCenter: parent.verticalCenter; onClicked: link.copy(card.code) }
            }
            Text { width: parent.width; wrapMode: Text.Wrap; color: "#cfc8dd"; font.pixelSize: 13; text: "Works for 5 minutes, for one device." + (card.address ? " If that device asks for an address, it's " + card.address + "." : "") }
        }
        Rectangle { width: parent.width; height: 1; color: "#20ffffff" }

        Text { text: "Type a code from another device"; color: "#ffffff"; font.pixelSize: 15; font.weight: Font.DemiBold }
        Flow {
            width: parent.width; spacing: 8; visible: card.others.length > 0
            Repeater {
                model: card.others
                PushButton { required property var modelData; text: modelData.name; main: where.text === modelData.at; implicitHeight: 36; onClicked: { where.text = modelData.at; typed.forceActiveFocus() } }
            }
        }
        Row {
            width: parent.width; spacing: 8
            Field { id: where; width: 158; placeholderText: "192.168.1.20" }
            Field { id: typed; width: parent.width - 158 - go.width - 16; placeholderText: "Code"; onAccepted: go.clicked() }
            PushButton { id: go; main: true; text: card.busy ? "Pairing" : "Pair"; enabled: !card.busy && !!where.text && typed.text.length > 11; onClicked: { if (!enabled) return; card.problem = ""; card.busy = true; link.run({ do: "pair", at: where.text, code: typed.text }) } }
        }
        Text { visible: !!card.problem; width: parent.width; wrapMode: Text.Wrap; text: card.problem; color: "#ffb4c0"; font.pixelSize: 14; textFormat: Text.PlainText }
        PushButton { anchors.right: parent.right; text: "Close"; onClicked: card.closed() }
    }
    onOthersChanged: { const ready = others.filter(o => o.pairing); if (!where.text && ready.length === 1) where.text = ready[0].at }
    onVisibleChanged: if (!visible) { typed.text = ""; where.text = ""; problem = ""; busy = false }
}
