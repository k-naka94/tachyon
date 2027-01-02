import QtQuick
import QtQuick.Window
import QtQuick.Dialogs

Window {
    id: win
    width: 1000; height: 740
    minimumWidth: 720; minimumHeight: 640
    visible: true
    title: "Tachyon"
    color: "transparent"

    property var devices: []
    property var to: []                // the ids of the chosen devices
    // Everyone who is at the party when Send is pressed.
    property bool party: false
    property bool toParty: false
    // The party card is wide enough to reach the buttons at the top in a small window.
    readonly property bool atParty: pair.visible && pair.page === "party"
    property bool partyNext: false     // back to everyone after a second try for a few of them
    readonly property var guests: devices.filter(d => d.guest)
    // Everyone at the party: the guests, and your own phones that have Tachyon open.
    readonly property var crowd: party ? devices.filter(d => d.near && (d.guest || d.phone)) : []
    /** The device with this name, for its color. Always shown as there, because it is talking to us. */
    function named(name) { const d = devices.filter(d => d.name === name); return d.length === 1 && d[0].tint ? { tint: d[0].tint, near: true } : null }
    readonly property var targets: toParty ? crowd : devices.filter(d => to.includes(d.id))
    readonly property string who: toParty && targets.length !== 1 ? "the party" : targets.length === 1 ? targets[0].name : targets.length ? targets.length + " devices" : "the other device"
    property var parts: []             // how each one is doing, when sending to several
    property string note: ""
    property int left: 0
    property var offers: []
    readonly property var offer: offers.length ? offers[0] : null
    property var arrivedPaths: []
    property string arrivedFrom: ""
    property string arrivedWho: ""     // the id of who sent it
    property bool arrivedAll: true     // false when there are too many to send again in one go
    // ---- passing on what arrived ----
    property bool passing: false       // the chooser on the offer card is open
    property var passTo: []            // who is ticked there
    property var passes: ({})          // by sender: who gets it once it is here
    property var aside: null           // what was in orbit and chosen before something is sent on
    readonly property var others: offer ? crowd.concat(devices.filter(d => !d.elsewhere && !crowd.includes(d))).filter(d => d.id !== offer.who && d.near) : []
    property string speed: ""
    property string lost: ""           // who we lost touch with in the middle of a transfer
    property real lostAt: 0
    property bool receiving: false
    property string folderName: ""
    property string sentTo: ""         // shown for a moment after everything arrived

    function size(n) { for (const u of ["bytes", "KB", "MB", "GB"]) { if (n < 1000) return (u === "bytes" ? n : n.toFixed(1)) + " " + u; n /= 1000 } return n.toFixed(1) + " TB" }
    function add(list, at) {
        if (!list.length) { note = "There is nothing to add there."; return }
        if (!stage.add(list, at)) { note = "Let this one finish first."; return }
        note = ""; arrivedPaths = []; stage.forget()
    }
    function paste() { const got = link.paste(); got.length ? add(got) : note = "There is nothing to paste yet. Copy something first." }
    function send() {
        if (stage.phase !== "hold" || !stage.count) return
        if (!targets.length) { pair.open(toParty ? "party" : ""); return }
        note = ""; parts = []; speed = ""; left = 0; found()
        link.run({ do: "send", to: targets.map(d => d.id), paths: stage.paths() })
        stage.send(); sound.play("send")
    }
    /** Sends what arrived. Anything that was waiting in orbit steps aside until it is done. */
    function sendOn(paths, ids) {
        if (stage.phase !== "hold" || receiving || aside) return false
        const got = link.lookAt(paths)
        if (!got.length) { note = "Those files aren't there any more."; quiet.restart(); return false }
        aside = { mine: stage.paths(), to: to, toParty: toParty, passed: !!ids }
        if (ids) { to = ids; toParty = false }
        preview.open = false; stage.clear(); arrivedPaths = []; stage.forget()
        stage.add(got, Qt.point(stage.cx, stage.height - 120))
        send()
        return true
    }
    function restore() {
        const was = aside; aside = null
        if (!was) return
        if (was.passed) { to = was.to.filter(id => devices.some(d => d.id === id)); toParty = was.toParty && party }
        if (was.mine.length) stage.add(link.lookAt(was.mine))
    }
    /** Starts the next one that was promised, as soon as nothing else is moving. */
    property var due: []
    function passNext() {
        if (!due.length || stage.phase !== "hold" || receiving || aside || sentPause.running) return
        const next = due[0]; due = due.slice(1)
        const ids = next.ids.filter(id => devices.some(d => d.id === id))
        if (!ids.length) { note = "Saved here. Whoever you chose has left, so it wasn't passed on."; return }
        sendOn(next.paths, ids)
    }
    Timer { interval: 300; repeat: true; running: win.due.length > 0; onTriggered: win.passNext() }
    function moved(e) {
        if (lost) { found(); note = "Back on. Carrying on from where it stopped."; quiet.restart() }
        speed = e.speed ? size(e.speed) + "/s" : ""
        stage.progress = e.total ? e.done / e.total : 1
        sound.pull(e.pull, e.rise)
    }
    // ---- a dropped connection: said at once, heard once, and plain to see until it is over ----
    function dropped(who) {
        if (lost) return
        lost = who; lostAt = Date.now(); speed = ""; note = ""; stage.lost = true
        sound.pull(0, 0); sound.play("back")
        if (!win.active) link.notify("Lost the connection to " + who, "It carries on by itself when the connection is back.")
    }
    function found() { lost = ""; stage.lost = false; gaveUp.stop() }
    function decide(yes) {
        if (!offer) return
        link.run({ do: "answer", offer: offer.offer, accept: yes })
        if (yes && passing && passTo.length) { const all = Object.assign({}, passes); all[offer.who] = passTo; passes = all }
        else if (yes) { const all = Object.assign({}, passes); delete all[offer.who]; passes = all }
        passing = false
        if (yes) { found(); speed = ""; receiving = true; stage.forget(); arrivedPaths = [] }
        offers = offers.slice(1)
    }

    // ---- the big preview ----
    function look(i, mine) {
        const it = stage.item(i, mine), all = stage.order(mine)
        if (!it) { preview.open = false; return }
        preview.mine = mine; preview.index = i; preview.at = Math.max(0, all.indexOf(i)); preview.of = all.length
        preview.info = {}; preview.item = it; preview.info = link.details(it.path)
        if (!preview.open) { preview.from = stage.spot(i, mine); menu.visible = false; preview.open = true }
    }
    function turn(by) { const all = stage.order(preview.mine), n = all.length; if (n > 1) look(all[(preview.at + by + n) % n], preview.mine) }
    function removeShown() { preview.open = false; stage.drop(preview.index) }
    function swapShown() {
        const where = link.folderOf(preview.item.path)
        if (preview.item.group === "folder") { folders.open(preview.item.path, true); return }
        if (String(where)) other.currentFolder = where
        other.open()
    }
    function swapTo(list) {
        if (!list.length || !preview.open) return
        if (stage.swap(preview.index, list[0])) look(preview.index, true)
        else { preview.open = false; note = list[0].name + " is already here."; quiet.restart() }
    }

    readonly property bool arrivedHere: arrivedPaths.length > 0 && stage.phase === "hold"
    readonly property string status: {
        if (lost) return receiving ? "Nothing is lost. It carries on when " + lost + " is back." : "Nothing is lost. Trying to reach " + lost + " again."
        if (note) return note
        if (receiving) return stage.progress >= 0 ? "Receiving, " + Math.floor(stage.progress * 100) + "%" + (speed ? ", " + speed : "") : "Receiving"
        if (stage.phase === "flight") {
            if (stage.answer === "no") return stage.why
            if (stage.answer === "yes") return stage.progress >= 1 ? "Finishing up on " + who : "Sending, " + Math.floor(Math.max(0, stage.progress) * 100) + "%" + (speed ? ", " + speed : "")
            return left ? "Waiting for " + who + ", " + left + " s" : "Reaching " + who
        }
        if (arrivedPaths.length) return "Saved in " + folderName
        return stage.count ? stage.summary : "Drop, paste or add something"
    }

    Connections {
        target: link
        function onOpened(items) { if (items.length) win.add(items); win.show(); win.raise(); win.requestActivate() }
        function onEvent(e) {
            switch (e.is) {
            case "devices":
                win.devices = e.paired; pair.others = e.others
                win.to = win.to.filter(id => e.paired.some(d => d.id === id && !d.elsewhere))
                win.passTo = win.passTo.filter(id => e.paired.some(d => d.id === id && d.near))
                if (!win.to.length && e.paired.length) win.to = [(e.paired.find(d => d.near && !d.guest) || e.paired.find(d => !d.elsewhere) || e.paired[0]).id]
                break
            case "ready": win.folderName = e.folder.split("/").pop(); break
            case "trouble": win.note = e.text; if (pair.visible) pair.problem = e.text; break
            case "waiting": win.left = e.seconds; break
            case "sending": stage.reply(true); win.moved(e); break
            case "parts": win.parts = e.parts; break
            case "reconnecting": win.dropped(win.who); break
            case "stalled": win.dropped(e.from || (win.who)); break
            case "skipped": win.note = "Left out " + e.name + ", which is a link or a special file."; quiet.restart(); break
            case "sent": win.found(); stage.reply(true); stage.progress = 1; sentPause.restart(); break
            case "not_sent": 
                // Heard already if the connection was lost only a moment ago.
                if (stage.phase === "flight" && stage.answer !== "no" && !(win.lost && Date.now() - win.lostAt < 2500)) sound.play("back")
                win.found(); sound.pull(0, 0); stage.progress = -1; win.left = 0; stage.reply(false, e.text); win.note = e.text
                // The next Send is only for those who missed it. What was set aside comes back first.
                if (win.aside && win.aside.mine.length) sentBack.restart()
                else if (e.why === "some") { win.to = e.missing; win.partyNext = win.partyNext || win.toParty; win.toParty = false }
                partsRest.restart(); break
            case "offer":
                win.offers = win.offers.concat([e]); sound.play("offer")
                if (!win.active) { link.notify(e.from + " wants to send you something", win.about(e)); win.alert(0) }
                break
            case "withdrawn": {
                const over = win.offers.find(o => o.offer === e.offer)
                win.offers = win.offers.filter(o => o.offer !== e.offer)
                if (over) { win.note = over.from + " took it back."; quiet.restart() }
                break
            }
            case "receiving": win.receiving = true; win.moved(e); break
            case "received":
                win.found(); sound.pull(0, 0); win.receiving = false; stage.progress = -1; win.note = ""
                win.arrivedPaths = e.places; win.arrivedFrom = e.from; win.arrivedWho = e.who; win.arrivedAll = e.places.length === e.count
                preview.open = false; stage.arrive(link.lookAt(e.places.slice(0, 60))); sound.play("done")
                if (win.passes[e.who]) { const all = Object.assign({}, win.passes); if (win.arrivedAll) win.due = win.due.concat([{ paths: e.places, ids: all[e.who] }]); else win.note = "Saved here. That's too many files to pass on in one go."; delete all[e.who]; win.passes = all }
                if (!win.active) link.notify("Received from " + e.from, e.count === 1 ? "1 item is in your folder." : e.count + " items are in your folder.")
                break
            case "interrupted":
                if (!win.receiving) break
                // The sender usually comes back by itself, so wait a little before putting it away.
                win.dropped(e.from); gaveUp.from = e.from; gaveUp.restart()
                break
            case "code": pair.code = e.code; pair.address = e.address || ""; codeEnds.interval = e.seconds * 1000; codeEnds.restart(); break
            case "invite": pair.rows = e.rows; inviteEnds.interval = e.seconds * 1000; inviteEnds.restart(); break
            case "party":
                if (e.on !== win.party) { win.party = e.on; win.toParty = e.on; win.partyNext = false; if (!e.on) { pair.partyRows = []; win.note = "The party is over. Everyone who joined it is forgotten."; quiet.restart() } }
                pair.invites = e.invites; break
            case "party_code": pair.problem = ""; pair.partyRows = e.rows; break
            case "joined": win.note = e.name + " is here" + (e.by ? ", invited by " + e.by : "") + "."; quiet.restart(); break
            case "code_closed": pair.code = ""; break
            case "paired":
                // A code stays on screen, because more devices can use it. Nothing is chosen behind your back.
                if (pair.visible || !win.to.length) win.to = [e.id]
                if (pair.busy) pair.visible = false; else pair.joined = e.name
                win.note = "Paired with " + e.name + "."; quiet.restart()
                break
            case "not_paired": pair.busy = false; pair.problem = e.text; break
            }
        }
    }
    function about(o) {
        const what = o.top_level === 1 ? o.names[0] : o.names.slice(0, 3).join(", ") + (o.top_level > 3 ? " and " + (o.top_level - 3) + " more" : "")
        return what + "\n" + (o.files === 1 ? "1 file" : o.files + " files") + ", " + size(o.bytes)
    }
    // The hum under it all: airy when empty, and heavier with every file in orbit. It rests
    // while you are in another window, unless something is on its way.
    readonly property bool audible: win.active && win.visibility !== Window.Minimized || stage.phase === "flight" || receiving
    readonly property real weight: lost ? 0 : receiving || stage.phase === "flight" ? 1 : stage.count ? Math.min(1, .5 + stage.count * .05) : 0
    function hum() { audible && sound.on ? sound.orbit(1 - weight * .6, weight) : sound.orbit(0, 0) }
    onAudibleChanged: hum()
    onWeightChanged: hum()
    Connections { target: sound; function onOnChanged() { win.hum() } }
    Binding { target: link; property: "busy"; value: stage.phase === "flight" || win.receiving }
    Timer { id: quiet; interval: 5000; onTriggered: win.note = "" }
    Timer { id: sentPause; interval: 900; onTriggered: { win.sentTo = win.toParty && win.targets.length !== 1 ? "everyone's phone" : win.who; if (win.partyNext) { win.partyNext = false; win.toParty = win.party } win.parts = []; stage.finish(); stage.progress = -1; win.restore(); sound.pull(0, 0); sound.play("done"); sentNote.restart() } }
    Timer {
        id: gaveUp
        property string from: ""
        interval: 15000
        onTriggered: {
            win.found(); win.receiving = false; stage.progress = -1
            win.note = "The transfer from " + from + " stopped. It carries on if they send it again."
        }
    }
    // Nothing is lost when passing on fails: the files are saved here, and what was in orbit returns.
    Timer { id: sentBack; interval: 200; repeat: true; onTriggered: if (stage.phase === "hold") { stop(); stage.clear(); win.restore() } }
    Timer { id: partsRest; interval: 2500; onTriggered: if (stage.phase === "hold") win.parts = [] }
    Timer { id: sentNote; interval: 3200; onTriggered: win.sentTo = "" }
    Timer { id: codeEnds; onTriggered: if (pair.code) link.run({ do: "hide_code" }) }
    Timer { id: inviteEnds; onTriggered: pair.endInvite() }
    Timer { interval: 1000; repeat: true; running: win.left > 1 && stage.phase === "flight" && stage.answer === ""; onTriggered: win.left-- }

    // The blur has to be asked for once the window is really on screen.
    Timer { interval: 60; running: true; onTriggered: stage.frosted = link.frost(win) }
    onVisibilityChanged: if (win.visibility !== Window.Hidden && win.visibility !== Window.Minimized) Qt.callLater(() => stage.frosted = link.frost(win))

    Item {
        anchors.fill: parent
        focus: true
        Shortcut { sequences: ["Escape"]; onActivated: { menu.visible = false; if (folders.visible) folders.visible = false; else if (preview.open) preview.open = false; else if (pair.visible) pair.visible = false; else if (stage.phase === "flight") link.run({ do: "cancel" }) } }
        Shortcut { sequences: [StandardKey.Paste]; enabled: !pair.visible && !preview.open && !folders.visible; onActivated: win.paste() }
        Shortcut { sequences: [StandardKey.Open]; onActivated: files.open() }
        Shortcut { sequences: ["Left"]; enabled: preview.open; onActivated: win.turn(-1) }
        Shortcut { sequences: ["Right"]; enabled: preview.open; onActivated: win.turn(1) }
        Shortcut { sequences: [StandardKey.Delete]; enabled: preview.open && preview.mine; onActivated: win.removeShown() }

        Stage {
            id: stage
            anchors.fill: parent; anchors.bottomMargin: 70
            lively: win.active || phase === "flight" || progress >= 0 || calling || drop.containsDrag
            calling: !!win.offer; reading: preview.open
            onPicked: (index, mine) => win.look(index, mine)
            onPhaseChanged: if (phase !== "hold") preview.open = false
        }
        DropArea {
            id: drop
            anchors.fill: stage
            onDropped: d => {
                const got = d.hasUrls ? link.look(d.urls) : []
                if (got.length) win.add(got, Qt.point(d.x, d.y))
                else if (d.hasText) win.add(link.note(d.text), Qt.point(d.x, d.y))
                d.accept(Qt.CopyAction)
            }
            Rectangle { anchors.fill: parent; anchors.margins: 8; radius: 10; color: "#105a2fb0"; border.width: 2; border.color: "#b9a2ee"; visible: drop.containsDrag }
        }
        Text {
            id: headline
            // In a small window it goes under the buttons at the top instead of behind them.
            readonly property real edge: win.party && !win.atParty ? partyButton.x : devicesButton.x
            readonly property bool low: text !== "" && (parent.width + Math.min(implicitWidth, parent.width - 48)) / 2 > edge - 16
            anchors.horizontalCenter: parent.horizontalCenter; y: low ? 68 : 34
            width: Math.min(implicitWidth, parent.width - 48); elide: Text.ElideRight
            visible: text !== "" && !folders.visible; color: "#f6f3fc"; font.pixelSize: 26; font.weight: Font.DemiBold
            text: win.lost && !win.offer && !pair.visible ? "Lost the connection to " + win.lost : drop.containsDrag ? "Let go to drop it in" : win.offer || pair.visible ? "" : win.sentTo && !stage.count ? "It's all on " + win.sentTo : win.arrivedPaths.length ? "From " + win.arrivedFrom : !stage.count && stage.phase === "hold" && !win.receiving ? "Drop anything in here" : ""
            textFormat: Text.PlainText
        }

        // ---- one line for each device, when sending to several ----
        Column {
            anchors.horizontalCenter: parent.horizontalCenter; y: win.lost ? headline.y + 42 : 34; z: 500; spacing: 6
            visible: win.parts.length > 1 && !win.offer && !pair.visible && !preview.open
            Repeater {
                model: win.parts.slice(0, 6)
                Rectangle {
                    required property var modelData
                    readonly property string word: ({ reaching: "Reaching", waiting: "Waiting", sending: modelData.percent + "%", lost: "Reconnecting", sent: "Done", declined: "Declined", no_answer: "No answer", no_space: "No space" })[modelData.state] || "Couldn't send"
                    width: 290; height: 34; radius: 11; color: "#e617121f"; border.width: 1; border.color: "#24ffffff"
                    Dot { id: whose; x: 12; anchors.verticalCenter: parent.verticalCenter; device: ({ near: true, tint: (win.devices.find(d => d.id === modelData.id) || {}).tint }) }
                    Text { x: 35; width: parent.width - 58 - how.width; anchors.verticalCenter: parent.verticalCenter; elide: Text.ElideRight; text: modelData.name; color: "#f4f1fa"; font.pixelSize: 14; textFormat: Text.PlainText }
                    Text { id: how; anchors.right: parent.right; anchors.rightMargin: 13; anchors.verticalCenter: parent.verticalCenter; text: parent.word; font.pixelSize: 14; color: ["declined", "no_answer", "no_space", "changed", "failed"].includes(modelData.state) ? "#ffb4c0" : "#cdbcf7" }
                }
            }
            Text { visible: win.parts.length > 6; anchors.horizontalCenter: parent.horizontalCenter; text: "and " + (win.parts.length - 6) + " more"; color: "#cfc8dd"; font.pixelSize: 13 }
        }

        // ---- someone wants to send us something ----
        Card {
            visible: !!win.offer
            anchors.horizontalCenter: parent.horizontalCenter; y: 26; z: 900
            width: 380; height: asked.implicitHeight + 40
            Column {
                id: asked
                x: 20; y: 20; width: parent.width - 40; spacing: 8
                Dot { visible: !!win.offer && !!win.named(win.offer.from); width: 22; height: 22; anchors.horizontalCenter: parent.horizontalCenter; device: win.offer && win.named(win.offer.from) || {} }
                Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight; color: "#ffffff"; font.pixelSize: 19; font.weight: Font.DemiBold; textFormat: Text.PlainText; text: win.offer ? win.offer.from + " wants to send" : "" }
                Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.WrapAtWordBoundaryOrAnywhere; maximumLineCount: 4; elide: Text.ElideRight; color: "#cfc8dd"; font.pixelSize: 14; lineHeight: 1.2; textFormat: Text.PlainText; text: win.offer ? win.about(win.offer) : "" }
                Row {
                    topPadding: 8; spacing: 10; width: parent.width
                    PushButton { objectName: "decline"; width: (parent.width - 10) / 2; text: "Decline"; onClicked: win.decide(false) }
                    PushButton { objectName: "accept"; width: (parent.width - 10) / 2; main: true; text: win.passing ? "Accept and send" : "Accept"; enabled: !win.passing || win.passTo.length > 0; onClicked: win.decide(true) }
                }
                PushButton { objectName: "pass"; visible: win.others.length > 0 && !win.passing; width: parent.width; text: "Accept and pass on"; onClicked: { win.passTo = win.party ? win.others.filter(d => win.crowd.includes(d)).map(d => d.id) : win.others.length === 1 ? [win.others[0].id] : []; win.passing = true } }
                // Who else gets it. Everyone at the party is ticked to begin with.
                Column {
                    visible: win.passing; width: parent.width; topPadding: 4
                    Item {
                        width: parent.width; height: 30
                        Text { text: "Who else gets it?"; color: "#ffffff"; font.pixelSize: 15; font.weight: Font.Medium; anchors.verticalCenter: parent.verticalCenter }
                        Text {
                            readonly property bool every: win.passTo.length === win.others.length
                            visible: win.others.length > 1; anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
                            text: every ? "None" : "Everyone"; color: "#cdbcf7"; font.pixelSize: 14
                            MouseArea { objectName: "every"; anchors.fill: parent; anchors.margins: -8; cursorShape: Qt.PointingHandCursor; onClicked: win.passTo = parent.every ? [] : win.others.map(d => d.id) }
                        }
                    }
                    Flickable {
                        width: parent.width; height: Math.min(contentHeight, 40 * 5.5); contentHeight: picks.implicitHeight; clip: true; boundsBehavior: Flickable.StopAtBounds
                        Column {
                            id: picks
                            width: parent.width
                            Repeater {
                                model: win.passing ? win.others : []
                                Rectangle {
                                    id: pickRow
                                    required property var modelData
                                    readonly property bool on: win.passTo.includes(modelData.id)
                                    width: picks.width; height: 40; radius: 10; color: pickArea.containsMouse ? "#1effffff" : "transparent"
                                    Rectangle { x: 6; anchors.verticalCenter: parent.verticalCenter; width: 24; height: 24; radius: 12; color: pickRow.on ? "#8a5ce6" : "transparent"; border.width: 2; border.color: pickRow.on ? "#8a5ce6" : "#66ffffff"; Text { anchors.centerIn: parent; visible: pickRow.on; text: "✓"; color: "#ffffff"; font.pixelSize: 14; font.weight: Font.Bold } }
                                    Dot { x: 42; anchors.verticalCenter: parent.verticalCenter; device: pickRow.modelData }
                                    Text { x: 66; width: parent.width - 76; anchors.verticalCenter: parent.verticalCenter; elide: Text.ElideRight; text: pickRow.modelData.name; color: "#f4f1fa"; font.pixelSize: 15; textFormat: Text.PlainText }
                                    MouseArea {
                                        id: pickArea
                                        objectName: "pick " + pickRow.modelData.name
                                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                        Accessible.role: Accessible.CheckBox; Accessible.name: "Also send to " + pickRow.modelData.name; Accessible.checked: pickRow.on
                                        onClicked: { const id = pickRow.modelData.id; win.passTo = pickRow.on ? win.passTo.filter(x => x !== id) : win.passTo.concat([id]) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        MouseArea { anchors.fill: parent; visible: pair.visible; z: 790; onPressed: pair.visible = false }
        Folders { id: folders; objectName: "folders"; visible: false; anchors.centerIn: stage; z: 850; onClosed: visible = false; onChosen: path => swapping ? win.swapTo(link.lookAt([path])) : win.add(link.lookAt([path])) }
        Devices { id: pair; objectName: "pair"; visible: false; devices: win.devices.filter(d => !d.guest); guests: win.guests; people: win.guests.concat(win.crowd.filter(d => !d.guest)); party: win.party; anchors.centerIn: stage; z: 800; onClosed: visible = false }

        Preview {
            id: preview
            property int index: 0
            anchors.fill: parent; z: 850
            onClosed: open = false
            onStep: by => win.turn(by)
            onRemoved: win.removeShown()
            onSwapped: win.swapShown()
            onLocated: link.show([item.path])
        }

        PushButton { id: partyButton; objectName: "partying"; visible: win.party && !preview.open && !win.atParty && !folders.visible; main: true; text: win.crowd.length ? "Party, " + win.crowd.length : "Party"; implicitHeight: 40; anchors.right: devicesButton.left; anchors.rightMargin: 8; y: 16; z: 600; onClicked: pair.open("party") }
        PushButton { id: devicesButton; objectName: "devices"; text: "Devices"; implicitHeight: 40; anchors.right: parent.right; anchors.rightMargin: 64; y: 16; z: 600; visible: !preview.open && !win.atParty && !folders.visible; onClicked: pair.visible ? pair.visible = false : pair.open() }
        SoundButton { x: parent.width - width - 16; y: 16; z: 600; visible: !preview.open && !win.atParty && !folders.visible }

        // ---- bottom bar ----
        Rectangle {
            id: bar
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 70
            color: stage.frosted ? "#d90b0a0f" : "#fb0b0a0f"
            Rectangle { width: parent.width; height: 1; color: "#1fffffff" }
            Row {
                id: leftSide
                x: 14; anchors.verticalCenter: parent.verticalCenter; spacing: 8
                PushButton { text: "Add files"; enabled: stage.phase !== "flight"; onClicked: files.open() }
                PushButton { text: "Add folder"; visible: !win.arrivedHere || win.width > 1060; enabled: stage.phase !== "flight"; onClicked: { menu.visible = false; pair.visible = false; folders.open() } }
                PushButton { text: "Paste"; visible: !win.arrivedHere || win.width > 900; enabled: stage.phase !== "flight"; onClicked: win.paste() }
            }
            Text {
                objectName: "status"
                anchors.left: leftSide.right; anchors.right: rightSide.left; anchors.margins: 12; anchors.verticalCenter: parent.verticalCenter
                horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight
                color: "#d5cee2"; font.pixelSize: 14; text: win.status; textFormat: Text.PlainText
            }
            Row {
                id: rightSide
                anchors.right: parent.right; anchors.rightMargin: 14; anchors.verticalCenter: parent.verticalCenter; spacing: 8
                PushButton { visible: win.arrivedPaths.length > 0 && stage.phase === "hold"; text: win.width > 860 ? "Show in folder" : "Show"; onClicked: link.show(win.arrivedPaths) }
                PushButton { visible: win.arrivedPaths.length > 0 && stage.phase === "hold"; text: "Clear"; onClicked: { win.arrivedPaths = []; stage.forget() } }
                PushButton { visible: stage.phase === "flight"; text: "Cancel"; enabled: stage.answer !== "no" && stage.progress < 1; onClicked: link.run({ do: "cancel" }) }
                PushButton { objectName: "send"; visible: stage.phase === "hold" && (!win.arrivedPaths.length || win.arrivedAll); main: true; enabled: !win.targets.length || (stage.count > 0 || win.arrivedHere) && !win.receiving; width: Math.min(implicitWidth, win.arrivedHere ? 200 : 230); text: win.targets.length ? "Send to " + win.who : win.toParty ? "Invite friends" : "Pair a device"; onClicked: win.targets.length ? win.arrivedHere ? win.sendOn(win.arrivedPaths, null) : win.send() : pair.open(win.toParty ? "party" : "") }
                PushButton { visible: stage.phase === "hold" && win.devices.length > 0 && (!win.arrivedPaths.length || win.arrivedAll); text: "▾"; Accessible.name: "Choose a device"; onClicked: menu.visible = !menu.visible }
            }
        }
        MouseArea { anchors.fill: parent; visible: menu.visible; z: 690; onPressed: menu.visible = false }
        Card {
            id: menu
            visible: false; z: 700
            anchors.right: parent.right; anchors.rightMargin: 14; anchors.bottom: bar.top; anchors.bottomMargin: 8
            width: 310; height: list.implicitHeight + 16
            Column {
                id: list
                x: 8; y: 8; width: parent.width - 16
                Text { visible: win.devices.length > 1; width: parent.width; leftPadding: 10; rightPadding: 10; topPadding: 6; bottomPadding: 8; wrapMode: Text.Wrap; text: "Click a name to send only there, or the circles to send to several."; color: "#b7b0c6"; font.pixelSize: 13 }
                Rectangle {
                    width: list.width; height: 44; radius: 10; visible: win.party; color: all.containsMouse ? "#1effffff" : "transparent"
                    Rectangle { x: 8; anchors.verticalCenter: parent.verticalCenter; width: 24; height: 24; radius: 12; color: win.toParty ? "#8a5ce6" : "transparent"; border.width: 2; border.color: win.toParty ? "#8a5ce6" : "#66ffffff"; Text { anchors.centerIn: parent; visible: win.toParty; text: "✓"; color: "#ffffff"; font.pixelSize: 14; font.weight: Font.Bold } }
                    Text { x: 42; anchors.verticalCenter: parent.verticalCenter; text: "Everyone at the party"; color: "#f4f1fa"; font.pixelSize: 15; font.weight: Font.Medium }
                    Text { anchors.right: parent.right; anchors.rightMargin: 12; anchors.verticalCenter: parent.verticalCenter; text: win.crowd.length; color: "#cdbcf7"; font.pixelSize: 13 }
                    MouseArea { id: all; objectName: "everyone"; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { win.toParty = true; win.partyNext = false; menu.visible = false } }
                }
                Flickable {
                    width: parent.width; height: Math.min(contentHeight, 44 * 6.5); contentHeight: rows.implicitHeight; clip: true; boundsBehavior: Flickable.StopAtBounds
                    Column {
                    id: rows
                    width: parent.width
                    Repeater {
                    model: win.devices.filter(d => !d.elsewhere)
                    Rectangle {
                        id: line
                        required property var modelData
                        readonly property bool chosen: !win.toParty && win.to.includes(modelData.id)
                        width: rows.width; height: 44; radius: 10; color: pick.containsMouse ? "#1effffff" : "transparent"
                        MouseArea { id: pick; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { win.toParty = false; win.partyNext = false; win.to = [line.modelData.id]; menu.visible = false } }
                        Rectangle {
                            id: tick
                            x: 8; anchors.verticalCenter: parent.verticalCenter; width: 24; height: 24; radius: 12; visible: win.devices.length > 1
                            color: line.chosen ? "#8a5ce6" : "transparent"; border.width: 2; border.color: line.chosen ? "#8a5ce6" : hover.containsMouse ? "#b9a2ee" : "#66ffffff"
                            Accessible.role: Accessible.CheckBox; Accessible.name: "Send to " + line.modelData.name; Accessible.checked: line.chosen
                            Text { anchors.centerIn: parent; visible: line.chosen; text: "✓"; color: "#ffffff"; font.pixelSize: 14; font.weight: Font.Bold }
                            MouseArea {
                                id: hover
                                anchors.fill: parent; anchors.margins: -8; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                onClicked: { const id = line.modelData.id; win.partyNext = false; if (win.toParty) { win.toParty = false; win.to = [id] } else if (!line.chosen) win.to = win.to.concat([id]); else if (win.to.length > 1) win.to = win.to.filter(x => x !== id) }
                            }
                        }
                        Dot { id: dot; x: tick.visible ? 42 : 14; anchors.verticalCenter: parent.verticalCenter; device: line.modelData }
                        Text { x: dot.x + 24; width: parent.width - x - 76; anchors.verticalCenter: parent.verticalCenter; elide: Text.ElideRight; text: line.modelData.name; color: "#f4f1fa"; font.pixelSize: 15; textFormat: Text.PlainText }
                        Text { anchors.right: parent.right; anchors.rightMargin: 12; anchors.verticalCenter: parent.verticalCenter; text: line.modelData.near ? pair.tag(line.modelData).slice(0, -2) || "Ready" : "Not open"; color: line.modelData.near ? "#cdbcf7" : "#8f889e"; font.pixelSize: 12 }
                    }
                    }
                    }
                }
                Rectangle {
                    width: list.width; height: 44; radius: 10; color: another.containsMouse ? "#1effffff" : "transparent"
                    Text { x: 30; anchors.verticalCenter: parent.verticalCenter; text: "Manage devices"; color: "#cdbcf7"; font.pixelSize: 15 }
                    MouseArea { id: another; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { menu.visible = false; pair.open() } }
                }
            }
        }
    }
    FileDialog { id: files; title: "Add files"; fileMode: FileDialog.OpenFiles; onAccepted: win.add(link.look(selectedFiles)) }
    FileDialog { id: other; title: "Swap for another file"; onAccepted: win.swapTo(link.look([selectedFile])) }
}
