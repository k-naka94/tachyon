#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Observation

enum Clip: String, CaseIterable { case send, done, back, offer }

/// What the window knows and does. The parts that differ between a Mac and an iPhone are handed
/// in as closures, so this file also runs in the tests.
@MainActor
@Observable
final class Model {
    struct Shown: Equatable {
        var item: Item
        var mine: Bool
        var at: Int
        var of: Int
    }

    let stage = Stage()
    private(set) var devices: [Device] = []
    private(set) var strangers: [Stranger] = []
    /// The ids of the chosen devices.
    private(set) var to: [String] = []
    /// How each one is doing, when sending to several.
    private(set) var parts: [Part] = []
    private(set) var note = ""
    private(set) var left = 0
    private(set) var offers: [Event] = []
    private(set) var arrived: [String] = []
    private(set) var arrivedFrom = ""
    /// False when there are too many to send again in one go.
    private(set) var arrivedAll = true
    /// The chooser on the offer card is open, and who is ticked there.
    private(set) var passing = false
    private(set) var passTo: [String] = []
    /// By sender: who else gets it once it is here.
    @ObservationIgnored private var passes: [String: [String]] = [:]
    /// Received, and waiting for its turn to be passed on.
    @ObservationIgnored private var due: [(paths: [String], ids: [String])] = []
    /// What was in orbit and chosen before something is sent on.
    private struct Aside { var mine: [String]; var to: [String]; var toParty: Bool; var passed: Bool }
    @ObservationIgnored private var aside: Aside?
    private(set) var receiving = false
    /// Rounded down, so the window only redraws when the number changes.
    private(set) var percent = -1
    private(set) var speed = ""
    private(set) var sentTo = ""
    /// Who we lost touch with in the middle of a transfer.
    private(set) var lost = ""
    private(set) var shown: Shown?
    /// Where the preview grows out of.
    private(set) var shownFrom = CGPoint.zero

    enum Page { case list, scan, codes, party }
    var pairing = false { didSet { if !pairing { endPairing() } } }
    private(set) var page = Page.list
    private(set) var code = ""
    /// The code an iPhone scans, one text per row, with 1 for dark.
    private(set) var invite: [String] = []
    private(set) var address = ""
    private(set) var problem = ""
    private(set) var joining = false
    /// Who paired last while a code was showing.
    private(set) var joined = ""
    /// A party: guests who are forgotten when it ends.
    private(set) var party = false
    /// Whether guests may let in others.
    private(set) var invites = true
    private(set) var partyCode: [String] = []
    /// Send to everyone who is at the party at that moment.
    private(set) var toParty = false
    /// Back to everyone after a second try for a few of them.
    @ObservationIgnored private var partyNext = false

    @ObservationIgnored var folderName = ""
    @ObservationIgnored var look: ([String]) -> [Item] = { _ in [] }
    @ObservationIgnored var play: (Clip) -> Void = { _ in }
    /// The sound that builds up during a longer transfer: how loud, and how far it has risen.
    @ObservationIgnored var pull: (_ level: Double, _ rise: Double) -> Void = { _, _ in }
    @ObservationIgnored var notify: (_ title: String, _ text: String) -> Void = { _, _ in }
    /// Publishes what the core wants announced on the network.
    @ObservationIgnored var publish: (Event) -> Void = { _ in }
    /// Files that are no longer needed here.
    @ObservationIgnored var release: () -> Void = {}

    @ObservationIgnored private(set) var core: Core?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var waits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lostAt = Date.distantPast

    var guests: [Device] { devices.filter(\.isGuest) }
    /// Everyone at the party: the guests, and your own phones that have Tachyon open.
    var crowd: [Device] { party ? devices.filter { $0.near && ($0.isGuest || $0.isPhone) } : [] }
    /// Who could also get what is being offered.
    var others: [Device] {
        guard let offer else { return [] }
        let first = crowd.map(\.id)
        let rest = devices.filter { $0.near && !$0.isElsewhere && !first.contains($0.id) }
        return (crowd + rest).filter { $0.id != offer.who }
    }
    /// Nobody is listed twice while their phone is at the party in its browser.
    var choices: [Device] { devices.filter { !$0.isElsewhere } }
    var saved: [Device] { devices.filter { !$0.isGuest } }
    var targets: [Device] { toParty ? crowd : devices.filter { to.contains($0.id) } }
    var target: Device? { targets.first }
    var who: String { toParty && targets.count != 1 ? "the party" : targets.count > 1 ? "\(targets.count) devices" : target?.name ?? "the other device" }
    var offer: Event? { offers.first }
    /// The color of the phone with this name, when there is only one.
    func tint(of name: String) -> String? {
        let same = devices.filter { $0.name == name }
        return same.count == 1 ? same[0].tint : nil
    }
    /// True while bytes may be moving, or someone is deciding.
    var busy: Bool { stage.phase == .flight || receiving || offer != nil }
    var canSend: Bool { target != nil && stage.count > 0 && !receiving && stage.phase == .hold }
    /// How heavy the hum sounds: 0 for an empty orbit, 1 for a full one.
    var weight: Double { !lost.isEmpty ? 0 : receiving || stage.phase == .flight ? 1 : stage.count > 0 ? min(1, 0.5 + Double(stage.count) * 0.05) : 0 }

    // MARK: the core

    func start(settings: URL, folder: URL, name: String, port: Int? = nil, wait: Int? = nil) {
        stop()
        folderName = folder.lastPathComponent
        run += 1
        let run = run
        core = Core(settings: settings, folder: folder, name: name, port: port, wait: wait) { [weak self] event in
            guard let self else { return }
            // The main queue keeps the order in which things happened.
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.run == run { self.heard(event) } } }
        }
    }

    func stop() {
        run += 1
        core = nil
        offers = []
        stage.calling = false
        if stage.phase == .flight, stage.progress < 1 {
            stage.reply(false)
            say("That stopped when you left Tachyon. Send it again to carry on.", briefly: false)
        } else if receiving { say("That stopped when you left Tachyon. It carries on if they send it again.", briefly: false) }
        found()
        pull(0, 0)
        receiving = false
        stage.progress = -1
        left = 0
        strangers = []
        code = ""
        party = false
        toParty = false
        partyNext = false
        partyCode = []
        passes = [:]
        due = []
        passing = false
        restore()
        devices = saved.map { Device(id: $0.id, name: $0.name, near: false) }
    }

    func seen(key: String, at: String, text: [String: String]) { core?.run(["do": "seen", "key": key, "at": at, "text": text]) }
    func gone(key: String) { core?.run(["do": "gone", "key": key]) }

    private func after(_ seconds: Double, _ key: String, _ action: @escaping @MainActor () -> Void) {
        waits[key]?.cancel()
        waits[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if !Task.isCancelled { self?.waits[key] = nil; action() }
        }
    }

    func say(_ text: String, briefly: Bool = true) {
        note = text
        waits["note"]?.cancel()
        if briefly, !text.isEmpty { after(5, "note") { [weak self] in self?.note = "" } }
    }

    // MARK: adding and sending

    func add(_ items: [Item], at point: CGPoint? = nil) {
        guard !items.isEmpty else { return say("There is nothing to add there.") }
        guard stage.add(items, from: point) else { return say("Let this one finish first.") }
        say("")
        sentTo = ""
        putAway()
    }

    func choose(_ device: Device) { partyNext = false; toParty = false; to = [device.id] }
    func chooseParty() { partyNext = false; toParty = party }
    /// Adds a device to the chosen ones or takes it out. One always stays.
    func toggle(_ device: Device) {
        partyNext = false
        if toParty { toParty = false; to = [device.id] } else if !to.contains(device.id) { to.append(device.id) } else if targets.count > 1 { to.removeAll { $0 == device.id } }
    }

    func send() {
        guard stage.phase == .hold, stage.count > 0 else { return }
        guard target != nil else { meet(); return }
        guard core?.run(["do": "send", "to": targets.map(\.id), "paths": stage.paths]) == true else { return say("Tachyon isn't ready yet. Try again in a moment.") }
        say("")
        left = 0
        parts = []
        found()
        resetSpeed()
        shown = nil
        stage.send()
        play(.send)
    }

    // MARK: passing on

    /// Sends what arrived. Anything that was waiting in orbit steps aside until it is done.
    func sendOn() {
        guard target != nil else { return meet() }
        sendOn(arrived, to: nil)
    }

    private func sendOn(_ paths: [String], to ids: [String]?) {
        guard stage.phase == .hold, !receiving, aside == nil, core != nil else { return }
        let got = look(paths)
        guard !got.isEmpty else { return say("Those files aren't there any more.") }
        aside = Aside(mine: stage.paths, to: to, toParty: toParty, passed: ids != nil)
        if let ids { to = ids; toParty = false }
        closePreview()
        stage.clear()
        putAway()
        stage.add(got, from: CGPoint(x: stage.cx, y: stage.height - 120))
        send()
    }

    private func restore() {
        guard let was = aside else { return }
        aside = nil
        if was.passed { to = was.to.filter { id in devices.contains { $0.id == id } }; toParty = was.toParty && party }
        if !was.mine.isEmpty { stage.add(look(was.mine)) }
    }

    /// Starts the next one that was promised, as soon as nothing else is moving.
    private func passNext() {
        guard let next = due.first else { return }
        guard stage.phase == .hold, !receiving, aside == nil, waits["sent"] == nil else { return after(0.3, "due") { [weak self] in self?.passNext() } }
        due.removeFirst()
        let ids = next.ids.filter { id in devices.contains { $0.id == id } }
        if ids.isEmpty { say("Saved here. Whoever you chose has left, so it wasn't passed on.", briefly: false) } else { sendOn(next.paths, to: ids) }
        if !due.isEmpty { after(0.3, "due") { [weak self] in self?.passNext() } }
    }

    /// Opens the chooser on the offer. Everyone at the party is ticked to begin with.
    func passOn() {
        passTo = party ? others.filter { crowd.contains($0) }.map(\.id) : others.count == 1 ? [others[0].id] : []
        passing = true
    }
    func pass(_ id: String) { if passTo.contains(id) { passTo.removeAll { $0 == id } } else { passTo.append(id) } }
    func passAll() { passTo = passTo.count == others.count ? [] : others.map(\.id) }

    func cancel() { if stage.phase == .flight { core?.run(["do": "cancel"]) } }

    func decide(_ yes: Bool) {
        guard let offer else { return }
        core?.run(["do": "answer", "offer": offer.offer, "accept": yes])
        if yes { passes[offer.who] = passing && !passTo.isEmpty ? passTo : nil }
        passing = false
        if yes { found(); resetSpeed(); receiving = true; putAway() }
        offers.removeFirst()
        stage.calling = !offers.isEmpty
    }

    /// Clears what arrived from the window. The files stay where they were saved.
    func putAway() {
        arrived = []
        if let shown, !shown.mine { closePreview() }
        stage.forget()
    }

    // MARK: pairing

    func turnTo(_ next: Page) {
        endPairing()
        page = next
        if next == .scan { invitePhone() }
        if next == .party { core?.run(["do": "start_party"]) }
    }
    /// Opens the page for adding whoever is missing.
    func meet() { pairing = true; if toParty { turnTo(.party) } }
    func showParty() {
        if pairing, page == .party { pairing = false } else { pairing = true; turnTo(.party) }
    }
    func endParty() { core?.run(["do": "end_party"]); pairing = false }
    func letGuestsInvite(_ on: Bool) { core?.run(["do": "party_invites", "on": on]) }
    /// The code changes every few minutes, so the window asks again while it is on screen.
    func freshPartyCode() { if party { core?.run(["do": "party_code"]) } }
    func invitePhone() { problem = ""; core?.run(["do": "invite_phone"]) }
    func endInvite() {
        if !invite.isEmpty { core?.run(["do": "end_invite"]) }
        invite = []
    }
    func showCode() { problem = ""; core?.run(["do": "show_code"]) }
    func join(at: String, code: String) {
        guard !joining else { return }
        problem = ""
        joining = true
        if core?.run(["do": "pair", "at": at, "code": code]) != true { joining = false; problem = "Tachyon isn't ready yet. Try again in a moment." }
    }
    func forget(_ device: Device) {
        core?.run(["do": "forget", "id": device.id])
        if device.isGuest { freshPartyCode() }
    }

    private func hideCode() {
        if !code.isEmpty { core?.run(["do": "hide_code"]) }
        code = ""
    }

    private func endPairing() {
        hideCode()
        endInvite()
        page = .list
        joined = ""
        problem = ""
        joining = false
    }

    // MARK: the big preview

    private func row(_ mine: Bool) -> [Tile] { mine ? stage.tiles : stage.landed }

    func show(_ id: UUID, mine: Bool) {
        let all = row(mine)
        guard let at = all.firstIndex(where: { $0.id == id }) else { return closePreview() }
        if shown == nil { shownFrom = CGPoint(x: all[at].pose.x, y: all[at].pose.y) }
        shown = Shown(item: all[at].item, mine: mine, at: at, of: all.count)
        stage.reading = true
    }

    func turn(_ by: Int) {
        guard let shown, shown.of > 1 else { return }
        show(row(shown.mine)[(shown.at + by + shown.of) % shown.of].id, mine: shown.mine)
    }

    func closePreview() { shown = nil; stage.reading = false }

    func removeShown() {
        guard let shown, shown.mine else { return }
        closePreview()
        stage.remove(shown.item.id)
    }

    func swapShown(for items: [Item]) {
        guard let shown, shown.mine, let item = items.first else { return }
        if let id = stage.swap(shown.item.id, for: item) { show(id, mine: true) }
        else { closePreview(); say("\(item.name) is already here.") }
    }

    /// A click or tap on the globe and what is around it.
    func tap(at point: CGPoint) {
        if let id = stage.arrival(at: point) { return show(id, mine: false) }
        if let id = stage.tap(at: point) { show(id, mine: true) }
    }

    // MARK: words

    static func size(_ bytes: UInt64) -> String {
        var n = Double(bytes)
        if n < 1000 { return "\(bytes) bytes" }
        for unit in ["KB", "MB", "GB"] { n /= 1000; if n < 1000 { return String(format: "%.1f ", n) + unit } }
        return String(format: "%.1f TB", n / 1000)
    }

    static func about(_ offer: Event) -> String {
        let names = offer.topLevel == 1 ? offer.names.first ?? "" : offer.names.prefix(3).joined(separator: ", ")
        let more = offer.topLevel > 3 ? " and \(offer.topLevel - 3) more" : ""
        return names + more + "\n" + (offer.files == 1 ? "1 file" : "\(offer.files) files") + ", " + size(offer.bytes)
    }

    var status: String {
        let pace = "\(max(0, percent))%" + (speed.isEmpty ? "" : ", \(speed)")
        if !lost.isEmpty { return receiving ? "Nothing is lost. It carries on when \(lost) is back." : "Nothing is lost. Trying to reach \(lost) again." }
        if !note.isEmpty { return note }
        if receiving { return percent >= 0 ? "Receiving, \(pace)" : "Receiving" }
        if stage.phase == .flight {
            switch stage.answer {
            case .no: return "Everything is back."
            case .yes: return stage.progress >= 1 ? "Finishing up on \(who)" : "Sending, \(pace)"
            case .none: return left > 0 ? "Waiting for \(who), \(left) s" : "Reaching \(who)"
            }
        }
        if !arrived.isEmpty { return "Saved in \(folderName)" }
        return stage.count > 0 ? stage.summary : "Drop, paste or add something"
    }

    var title: String {
        if offer != nil || pairing { return "" }
        if !lost.isEmpty { return "Lost the connection to \(lost)" }
        if !sentTo.isEmpty, stage.count == 0 { return "It's all on \(sentTo)" }
        if !arrived.isEmpty { return "From \(arrivedFrom)" }
        return stage.count == 0 && stage.phase == .hold && !receiving ? "Drop anything in here" : ""
    }

    private func resetSpeed() { speed = ""; percent = -1 }

    private func moved(_ e: Event) {
        if !lost.isEmpty { found(); say("Back on. Carrying on from where it stopped.") }
        speed = e.speed > 0 ? Self.size(e.speed) + "/s" : ""
        pull(e.pull, e.rise)
        stage.progress = e.total > 0 ? Double(e.done) / Double(e.total) : 1
        let whole = Int(stage.progress * 100)
        if whole != percent { percent = whole }
    }

    /// A dropped connection: said at once, heard once, and plain to see until it is over.
    private func dropped(_ who: String) {
        guard lost.isEmpty else { return }
        lost = who
        lostAt = Date()
        stage.lost = true
        speed = ""
        say("")
        pull(0, 0)
        play(.back)
        notify("Lost the connection to \(who)", "It carries on by itself when the connection is back.")
    }

    private func found() {
        lost = ""
        stage.lost = false
        waits["gaveUp"]?.cancel()
    }

    /// Nothing is lost when passing on fails: the files are saved here, and what was in orbit returns.
    private func putBack() {
        after(0.2, "putBack") { [weak self] in
            guard let self else { return }
            guard self.stage.phase == .hold else { return self.putBack() }
            self.stage.clear()
            self.restore()
        }
    }

    private func count() {
        after(1, "left") { [weak self] in
            guard let self, self.left > 1, self.stage.phase == .flight, self.stage.answer == .none else { return }
            self.left -= 1
            self.count()
        }
    }

    // MARK: what the core says

    func heard(_ e: Event) {
        switch e.kind {
        case "announce": publish(e)
        case "devices":
            devices = e.paired
            strangers = e.others
            to.removeAll { id in !devices.contains { $0.id == id && !$0.isElsewhere } }
            passTo.removeAll { id in !devices.contains { $0.id == id && $0.near } }
            if to.isEmpty, let first = devices.first(where: { $0.near && !$0.isGuest }) ?? choices.first { to = [first.id] }
        case "parts": if stage.phase == .flight { parts = e.parts }
        case "trouble": say(e.text, briefly: false)
        case "waiting": left = e.seconds; count()
        case "sending":
            guard stage.phase == .flight else { break }
            stage.reply(true)
            moved(e)
        case "reconnecting": if stage.phase == .flight { dropped(who) }
        case "stalled":
            if !e.from.isEmpty { if receiving { dropped(e.from) } } else if stage.phase == .flight { dropped(who) }
        case "skipped": say("Left out \(e.name), which is a link or a special file.")
        case "sent":
            found()
            stage.reply(true)
            stage.progress = 1
            let name = who
            after(0.9, "sent") { [weak self] in
                guard let self else { return }
                self.sentTo = self.toParty && self.targets.count != 1 ? "everyone's phone" : name
                if self.partyNext { self.partyNext = false; self.toParty = self.party }
                self.parts = []
                self.stage.clear()
                self.restore()
                self.resetSpeed()
                self.pull(0, 0)
                self.release()
                self.play(.done)
                self.after(3.2, "sentTo") { [weak self] in self?.sentTo = "" }
            }
        case "not_sent":
            // Heard already if the connection was lost only a moment ago.
            let heard = !lost.isEmpty && Date().timeIntervalSince(lostAt) < 2.5
            if stage.phase == .flight, stage.answer != .no, !heard { play(.back) }
            found()
            pull(0, 0)
            stage.progress = -1
            left = 0
            stage.reply(false)
            say(e.text, briefly: false)
            // The next Send is only for those who missed it.
            if let aside, !aside.mine.isEmpty { putBack() } else if e.why == "some" { to = e.missing; partyNext = partyNext || toParty; toParty = false }
            after(2.5, "parts") { [weak self] in if let self, self.stage.phase == .hold { self.parts = [] } }
        case "offer":
            offers.append(e)
            stage.calling = true
            play(.offer)
            notify("\(e.from) wants to send you something", Self.about(e))
        case "withdrawn":
            guard let over = offers.first(where: { $0.offer == e.offer }) else { break }
            offers.removeAll { $0.offer == e.offer }
            stage.calling = !offers.isEmpty
            say("\(over.from) took it back.")
        case "receiving": receiving = true; moved(e)
        case "received":
            found()
            pull(0, 0)
            receiving = false
            stage.progress = -1
            resetSpeed()
            say("")
            closePreview()
            arrived = e.places
            arrivedFrom = e.from
            arrivedAll = e.places.count == e.count
            stage.arrive(look(Array(e.places.prefix(60))))
            if let ids = passes.removeValue(forKey: e.who) {
                if arrivedAll { due.append((e.places, ids)); after(0.3, "due") { [weak self] in self?.passNext() } }
                else { say("Saved here. That's too many files to pass on in one go.", briefly: false) }
            }
            play(.done)
            notify("Received from \(e.from)", e.count == 1 ? "1 item is saved." : "\(e.count) items are saved.")
        case "interrupted":
            guard receiving else { break }
            // The sender usually comes back by itself, so wait a little before putting it away.
            dropped(e.from)
            after(15, "gaveUp") { [weak self] in
                guard let self else { return }
                self.found()
                self.receiving = false
                self.stage.progress = -1
                self.say("The transfer from \(e.from) stopped. It carries on if they send it again.", briefly: false)
            }
        case "code": code = e.code; address = e.address; after(Double(e.seconds), "code") { [weak self] in self?.hideCode() }
        case "invite": invite = e.rows; after(Double(e.seconds), "invite") { [weak self] in self?.endInvite() }
        case "party":
            if e.on != party {
                party = e.on
                toParty = e.on
                partyNext = false
                if !e.on { partyCode = []; say("The party is over. Everyone who joined it is forgotten.") }
            }
            invites = e.invites
        case "party_code": problem = ""; partyCode = e.rows
        case "joined": say("\(e.name) is here" + (e.by.isEmpty ? "." : ", invited by \(e.by)."))
        case "code_closed": code = ""
        case "paired":
            // A code stays on screen, because more devices can use it. Nothing is chosen behind your back.
            if pairing || to.isEmpty { to = [e.id] }
            if joining { pairing = false } else { joined = e.name }
            say("Paired with \(e.name).")
        case "not_paired": joining = false; problem = e.text
        default: break
        }
    }
}
