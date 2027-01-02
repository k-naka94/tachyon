import QtQuick

// Everything about other devices: the saved ones, and the two ways to add one.
Card {
    id: card
    property var devices: []
    property var others: []
    property string code: ""
    property string address: ""
    property string problem: ""
    property bool busy: false
    property string joined: ""         // who paired last while a code was showing
    // The code an iPhone scans, one text per row, with 1 for dark.
    property var rows: []
    property string page: "list"       // "list", "codes" or "scan"
    signal closed()
    function open(at) { page = at || "list"; visible = true; joined = ""; if (page === "scan") link.run({ do: "invite_phone" }) }
    function endInvite() { if (rows.length) { rows = []; link.run({ do: "end_invite" }) } }
    function leave() {
        endInvite(); if (code) link.run({ do: "hide_code" })
        typed.text = ""; where.text = ""; problem = ""; busy = false; joined = ""
    }
    function back() { leave(); page = "list" }
    width: 440
    height: (page === "scan" ? scan : page === "codes" ? codes : list).implicitHeight + 44
    onVisibleChanged: if (!visible) leave()
    onOthersChanged: { const ready = others.filter(o => o.pairing); if (!where.text && ready.length === 1) where.text = ready[0].at }

    component Title: Text { color: "#ffffff"; font.pixelSize: 21; font.weight: Font.DemiBold }
    component Heading: Text { color: "#ffffff"; font.pixelSize: 15; font.weight: Font.DemiBold }
    component Quiet: Text { width: parent.width; wrapMode: Text.Wrap; color: "#cfc8dd"; font.pixelSize: 14; lineHeight: 1.25; textFormat: Text.PlainText }

    Column {
        id: list
        visible: card.page === "list"
        x: 22; y: 22; width: parent.width - 44; spacing: 14
        Title { text: "Devices" }
        Quiet { text: card.devices.length ? "Paired devices are saved only on this computer." : "Nothing is paired yet. You only pair each device once, and it's saved only on this computer." }
        // Long lists scroll, so the card always fits the window.
        Flickable {
            width: parent.width; visible: card.devices.length > 0
            height: Math.min(contentHeight, 53 * 4.5); contentHeight: saved.implicitHeight; clip: true; boundsBehavior: Flickable.StopAtBounds
            Column {
            id: saved
            width: parent.width
            Repeater {
                model: card.devices
                Item {
                    id: row
                    required property var modelData
                    property bool sure: false
                    width: parent.width; height: 52
                    Rectangle { width: parent.width; height: 1; color: "#1cffffff" }
                    Rectangle { x: 2; anchors.verticalCenter: parent.verticalCenter; width: 9; height: 9; radius: 5; color: row.modelData.near ? "#a98be8" : "#4c4658" }
                    Column {
                        x: 24; width: parent.width - 34 - remove.width; anchors.verticalCenter: parent.verticalCenter; spacing: 1
                        Text { width: parent.width; elide: Text.ElideRight; text: row.modelData.name; color: "#f4f1fa"; font.pixelSize: 15; font.weight: Font.Medium; textFormat: Text.PlainText }
                        Text { width: parent.width; elide: Text.ElideRight; text: row.sure ? "Needs a new code to connect again." : row.modelData.near ? "Ready" : "Not open right now"; color: row.sure ? "#ffb4c0" : "#b7b0c6"; font.pixelSize: 12 }
                    }
                    PushButton {
                        id: remove
                        anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; implicitHeight: 34; font.pixelSize: 14
                        text: row.sure ? "Yes, remove" : "Remove"; Accessible.name: text + " " + row.modelData.name
                        onClicked: row.sure ? link.run({ do: "forget", id: row.modelData.id }) : row.sure = true
                        onHoveredChanged: if (!hovered) row.sure = false
                    }
                }
            }
            Rectangle { width: parent.width; height: 1; color: "#1cffffff" }
            }
        }
        Heading { text: card.devices.length ? "Add another" : "Add one" }
        Row {
            width: parent.width; spacing: 8
            PushButton { objectName: "iphone"; main: true; width: (parent.width - 8) / 2; text: "Pair an iPhone"; onClicked: card.open("scan") }
            PushButton { objectName: "computer"; width: (parent.width - 8) / 2; text: "Mac, Linux or Android"; onClicked: card.open("codes") }
        }
        Quiet { visible: !!card.problem; text: card.problem; color: "#ffb4c0" }
        Item {
            width: parent.width; height: 42
            Text { anchors.verticalCenter: parent.verticalCenter; text: "Tachyon " + link.version; color: "#a29bb2"; font.pixelSize: 13 }
            PushButton { anchors.right: parent.right; text: "Close"; onClicked: card.closed() }
        }
    }

    Column {
        id: scan
        visible: card.page === "scan"
        x: 22; y: 22; width: parent.width - 44; spacing: 14
        Title { text: "Pair an iPhone" }
        Quiet { text: card.joined ? "Paired with " + card.joined + ". Scan with the next iPhone, or close this." : "Point the iPhone's camera at this code and open it in Safari. Several iPhones can scan it at the same time."; color: card.joined ? "#cdbcf7" : "#cfc8dd" }
        ScanCode { rows: card.rows; visible: card.rows.length > 0; anchors.horizontalCenter: parent.horizontalCenter }
        Quiet { font.pixelSize: 13; text: card.problem || (card.rows.length ? "Tachyon already on that iPhone? Open it there, tap ▾ and then Add a computer.\n\nNeeds the same network and iOS 26.4 or newer. If it can't connect, allow UDP port 47810 in this computer's firewall." : "This code has expired. Go back and show a new one."); color: card.problem ? "#ffb4c0" : "#cfc8dd" }
        PushButton { anchors.right: parent.right; text: card.joined ? "Close" : "Back"; main: !!card.joined; onClicked: card.joined ? card.closed() : card.back() }
    }

    Column {
        id: codes
        visible: card.page === "codes"
        x: 22; y: 22; width: parent.width - 44; spacing: 14
        Title { text: "Pair a Mac, Linux or Android device" }
        Quiet { text: "Show a code on one device and type it on the other." }

        Heading { topPadding: 4; text: "Show a code here" }
        PushButton { visible: !card.code; text: "Show code"; onClicked: { card.problem = ""; link.run({ do: "show_code" }) } }
        Column {
            visible: !!card.code; width: parent.width; spacing: 6
            Row {
                spacing: 14
                Text { text: card.code; color: "#ffffff"; font.pixelSize: 30; font.weight: Font.Bold; font.family: "monospace"; font.letterSpacing: 1 }
                PushButton { text: "Copy"; implicitHeight: 34; anchors.verticalCenter: parent.verticalCenter; onClicked: link.copy(card.code) }
            }
            Quiet { font.pixelSize: 13; text: (card.joined ? "Paired with " + card.joined + ". Type it on the next device, or close this." : "Works for 5 minutes, for as many devices as you like.") + (card.address ? " If that device asks for an address, it's " + card.address + "." : "") }
        }
        Rectangle { width: parent.width; height: 1; color: "#20ffffff" }

        Heading { text: "Type a code from another device" }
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
        Quiet { visible: !!card.problem; text: card.problem; color: "#ffb4c0" }
        PushButton { anchors.right: parent.right; text: "Back"; onClicked: card.back() }
    }
}
