// Runs the app's own logic without a window, two copies against each other over the network.
// On Linux or a Mac: sh apps/apple/Tests/run.sh
import Foundation

func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { print("FAILED at line \(line): \(what)"); exit(1) }
    print("ok  \(what)")
}

@MainActor
final class Window {
    let model = Model()
    let folder: URL
    var heard: [Clip] = []
    var card: Event?

    init(_ name: String, _ port: Int, in root: URL) {
        folder = root.appendingPathComponent(name + "/in")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.look = { $0.map(Window.item) }
        model.play = { [unowned self] in heard.append($0) }
        model.publish = { [unowned self] in card = $0 }
        model.stage.width = 960
        model.stage.height = 640
        model.start(settings: root.appendingPathComponent(name + "/settings"), folder: folder, name: name, port: port, wait: 2)
        check(model.core != nil, "\(name) starts")
    }

    static func item(_ path: String) -> Item {
        let url = URL(fileURLWithPath: path), ext = url.pathExtension.uppercased()
        return Item(path: path, name: url.lastPathComponent, group: ["JPG", "PNG"].contains(ext) ? "photo" : ext, ext: ext)
    }
}

@MainActor
func wait(_ what: String, _ windows: [Window], until done: () -> Bool) async {
    for _ in 0..<1500 {
        if done() { return check(true, what) }
        windows.forEach { $0.model.stage.step(1.0 / 60) }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    check(false, what + " (status: \(windows.map(\.model.status)))")
}

@MainActor
func finite(_ s: Stage) -> Bool {
    (s.tiles + s.landed).allSatisfy { [$0.pose.x, $0.pose.y, $0.pose.size, $0.pose.stretch, $0.pose.turn].allSatisfy(\.isFinite) }
}

/// The arithmetic on its own, at the sizes the app has to fit.
@MainActor
func shapes() {
    for (w, h, touch) in [(960.0, 640.0, false), (720, 490, false), (1800, 1000, false), (393, 640, true), (320, 440, true), (744, 1000, true), (812, 300, true)] {
        let s = Stage()
        s.width = w; s.height = h; s.touch = touch
        let names = (0..<6).map { "/p\($0).jpg" } + ["/a.zip"] + (0..<4).map { "/n\($0).md" }
        check(s.add(names.map(Window.item)), "\(Int(w))x\(Int(h)): files go in")
        s.add([Window.item("/p0.jpg")])
        check(s.count == 11 && s.piles.map(\.tiles.count) == [6, 1, 4], "three piles, no doubles")
        for _ in 0..<2000 {
            s.step(1.0 / 60)
        }
        for t in s.tiles { check(t.pose.x > 0 && t.pose.x < w && t.pose.y > 0 && t.pose.y < h, "\(t.item.name) is on screen") }

        // Tapping a pile opens it, and every card in it can be picked.
        let front = s.piles[0].tiles[0].pose
        check(s.tap(at: CGPoint(x: front.x, y: front.y)) == nil && s.open == "photo", "a tap opens the pile")
        if !touch { s.pointer = CGPoint(x: front.x, y: front.y) }
        for _ in 0..<90 { s.step(1.0 / 60) }
        check(s.open == "photo", "it stays open")
        for t in s.piles[0].tiles.prefix(s.spread) {
            check(t.pose.x > 20 && t.pose.x < w - 20, "\(t.item.name) fits in the fan")
            s.pointer = touch ? nil : CGPoint(x: t.pose.x, y: t.pose.y)
            check(s.tap(at: CGPoint(x: t.pose.x, y: t.pose.y)) == t.id, "\(t.item.name) can be picked")
        }
        s.pointer = nil
        if touch { check(s.tap(at: CGPoint(x: w / 2, y: h - 4)) == nil, "a tap elsewhere picks nothing") }
        for _ in 0..<60 { s.step(1.0 / 60) }
        check(s.open == nil, "it closes when the pointer leaves")

        let second = s.piles[0].tiles[1].id
        check(s.swap(second, for: Window.item("/p0.jpg")) == nil, "no swapping for one that is here")
        let new = s.swap(second, for: Window.item("/other.png"))
        check(new != nil && s.piles[0].tiles[1].id == new, "a swap keeps its place")
        s.remove(new!)
        check(s.count == 10, "removing takes one away")
        s.send()
        for _ in 0..<400 { s.step(1.0 / 60) }
        check(s.tiles.allSatisfy { $0.along == 1 } && !s.add([Window.item("/late.md")]), "everything goes in, and nothing can be added")
        s.reply(false)
        for _ in 0..<400 { s.step(1.0 / 60); check2(finite(s)) }
        check(s.phase == .hold && s.count == 10, "a refusal spits it all back out")
        s.arrive(names.map(Window.item))
        for _ in 0..<400 { s.step(1.0 / 60) }
        let b = s.arrivals[0].tiles[0].pose
        check(s.arrival(at: CGPoint(x: b.x, y: b.y)) == s.arrivals[0].tiles[0].id && finite(s), "arrivals can be looked at")
    }
}
@MainActor func check2(_ ok: Bool) { if !ok { check(false, "a position stopped being a number") } }

@MainActor
func run() async throws {
    shapes()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tachyon-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let a = Window("Mac", 47951, in: root), b = Window("iPhone", 47952, in: root), both = [a, b]
    await wait("both say what to announce", both) { a.card != nil && b.card != nil }
    check(a.card!.record["name"] == "" && a.card!.service == "_tachyon._tcp.", "the name stays private")
    func meet() {
        a.model.seen(key: "b", at: "127.0.0.1:\(b.card!.port)", text: b.card!.record)
        b.model.seen(key: "a", at: "127.0.0.1:\(a.card!.port)", text: a.card!.record)
    }
    b.model.pairing = true
    b.model.showCode()
    await wait("a code shows", both) { !b.model.code.isEmpty && b.card!.record["pair"] == "1" }
    meet()
    await wait("the other device is found", both) { a.model.strangers.contains { $0.name == "iPhone" && $0.pairing } }
    a.model.pairing = true
    a.model.join(at: a.model.strangers[0].at, code: "aaaa-aaaa-aaaa")
    await wait("a wrong code is refused", both) { !a.model.problem.isEmpty && !a.model.joining }
    a.model.join(at: a.model.strangers[0].at, code: b.model.code)
    await wait("they pair", both) { !a.model.pairing && b.model.pairing && b.model.joined == "Mac" && a.model.target?.name == "iPhone" }
    check(!b.model.code.isEmpty, "the code stays for the next device")
    b.model.pairing = false
    meet()
    await wait("they see each other", both) { a.model.target?.near == true && b.model.target?.near == true }

    let files = try (0..<3).map { k -> String in
        let url = root.appendingPathComponent("photo \(k).jpg")
        try Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* (k + 7)) }).write(to: url)
        return url.path
    }
    a.model.add(files.map(Window.item))
    a.model.send()
    await wait("the offer arrives", both) { b.model.offer != nil }
    check(Model.about(b.model.offer!).hasSuffix("3 files, 900.0 KB"), "it says what is coming")
    b.model.decide(false)
    await wait("declined, and everything is back", both) { a.model.stage.phase == .hold && a.model.stage.count == 3 }
    check(try FileManager.default.contentsOfDirectory(atPath: b.folder.path).isEmpty && a.heard == [.send, .back], "nothing was saved")

    a.model.send()
    await wait("nobody answers in time", both) { a.heard == [.send, .back, .send, .back] && a.model.stage.phase == .hold }
    await wait("the question goes away", both) { b.model.offer == nil }

    a.model.send()
    await wait("asked again", both) { b.model.offer != nil }
    b.model.decide(true)
    await wait("it arrives", both) { b.model.arrived.count == 3 }
    await wait("the sender is ready again", both) { a.model.stage.phase == .hold && a.model.stage.count == 0 && a.model.sentTo == "iPhone" }
    for (k, file) in files.enumerated() {
        check(try Data(contentsOf: URL(fileURLWithPath: file)) == Data(contentsOf: b.folder.appendingPathComponent("photo \(k).jpg")), "photo \(k) is identical")
    }
    b.model.show(b.model.stage.landed[0].id, mine: false)
    b.model.turn(-1)
    check(b.model.shown?.at == 2, "the preview goes round")

    // What an iPhone does when it leaves the screen and comes back.
    b.model.stop()
    b.card = nil
    b.model.start(settings: root.appendingPathComponent("iPhone/settings"), folder: b.folder, name: "iPhone", port: 47952, wait: 2)
    await wait("it comes back on the same port", both) { b.card != nil && b.model.devices.count == 1 }
    meet()
    b.model.add([Window.item(files[0])])
    await wait("and sees the Mac", both) { b.model.target?.near == true }
    b.model.send()
    await wait("the Mac is asked", both) { a.model.offer != nil }
    b.model.cancel()
    await wait("cancelled", both) { b.model.stage.phase == .hold && b.model.stage.count == 1 && a.model.offer == nil }

    b.model.send()
    b.model.stop()
    await wait("leaving in the middle brings everything back", both) { b.model.stage.phase == .hold && b.model.stage.count == 1 && !b.model.busy }

    try await passedOn(root, files)
    await dropped(root)
    partying()

    // Settings that can't be used must fail softly.
    let bad = Model()
    try Data().write(to: root.appendingPathComponent("blocked"))
    bad.start(settings: root.appendingPathComponent("blocked/settings"), folder: root, name: "Bad")
    await wait("a failed start says why", both) { bad.core == nil && !bad.note.isEmpty }
}

/// What one device sends can go on to others, and what arrived can be sent again.
@MainActor
func passedOn(_ root: URL, _ files: [String]) async throws {
    let hub = Window("Hub", 47961, in: root), b = Window("Bee", 47962, in: root), c = Window("Cee", 47963, in: root), all = [hub, b, c]
    await wait("three say what to announce", all) { all.allSatisfy { $0.card != nil } }
    func meet() {
        for x in [b, c] {
            hub.model.seen(key: x.card!.name, at: "127.0.0.1:\(x.card!.port)", text: x.card!.record)
            x.model.seen(key: "hub", at: "127.0.0.1:\(hub.card!.port)", text: hub.card!.record)
        }
    }
    b.card!.name = "b"; c.card!.name = "c"
    hub.model.pairing = true
    hub.model.showCode()
    await wait("the hub shows a code", all) { !hub.model.code.isEmpty && hub.card!.record["pair"] == "1" }
    let code = hub.model.code
    for x in [b, c] {
        x.model.pairing = true
        x.model.join(at: "127.0.0.1:47961", code: code)
        await wait("one more pairs", all) { x.model.devices.count == 1 }
    }
    hub.model.pairing = false
    b.card!.name = "b"; c.card!.name = "c"
    meet()
    await wait("everyone sees the hub", all) { hub.model.devices.filter(\.near).count == 2 && b.model.target?.near == true && c.model.target?.near == true }

    let own = Window.item(files[2])
    hub.model.add([own])
    let before = hub.model.to
    b.model.add(files.prefix(2).map(Window.item))
    b.model.send()
    await wait("the hub is asked", all) { hub.model.offer != nil }
    check(hub.model.others.map(\.name) == ["Cee"], "whoever sent it doesn't get it again")
    hub.model.passOn()
    check(hub.model.passing && hub.model.passTo.count == 1, "the only other one is ticked")
    hub.model.decide(true)
    await wait("the other one is asked next, by itself", all) { c.model.offer != nil }
    check(c.model.offer!.from == "Hub" && c.model.offer!.files == 2, "for the same two files")
    c.model.decide(true)
    await wait("they arrive there too", all) { c.model.arrived.count == 2 && hub.model.stage.phase == .hold && hub.model.stage.count == 1 }
    check(hub.model.stage.paths == [own.path] && hub.model.to == before, "what was in orbit is back, and so is the choice")
    check(try Data(contentsOf: URL(fileURLWithPath: files[1])) == Data(contentsOf: c.folder.appendingPathComponent("photo 1.jpg")), "and it is identical")

    c.model.sendOn()
    await wait("what arrived goes back with one click", all) { hub.model.offer?.files == 2 }
    hub.model.decide(false)
    await wait("declined, and it is still there to send", all) { c.model.stage.phase == .hold && c.model.stage.count == 2 }

    b.model.add([Window.item(files[0])])
    b.model.send()
    await wait("the hub is asked again", all) { hub.model.offer != nil }
    hub.model.passOn()
    hub.model.decide(true)
    await wait("and the other one too", all) { c.model.offer != nil }
    c.model.decide(false)
    await wait("declined, so what was in orbit returns", all) { hub.model.stage.phase == .hold && hub.model.stage.paths == [own.path] }
    check(try FileManager.default.contentsOfDirectory(atPath: hub.folder.path).filter { !$0.hasPrefix(".") }.count == 3, "and it stays saved on the hub")
    all.forEach { $0.model.stop() }
}

/// A connection that drops is said and heard once, and the sound follows the transfer.
@MainActor
func dropped(_ root: URL) async {
    func tell(_ m: Model, _ json: String) { m.heard(try! JSONDecoder().decode(Event.self, from: Data(json.utf8))) }
    let m = Model()
    var heard: [Clip] = [], pulls: [Double] = []
    m.play = { heard.append($0) }
    m.pull = { level, _ in pulls.append(level) }
    tell(m, #"{"is":"receiving","from":"Mac","done":40,"total":100,"speed":2000000,"pull":0.5,"rise":0.1}"#)
    check(m.status == "Receiving, 40%, 2.0 MB/s" && pulls == [0.5] && m.weight == 1, "it shows the speed: \(m.status)")
    tell(m, #"{"is":"stalled","from":null}"#)
    check(m.lost.isEmpty, "the other direction is not this one's business")
    tell(m, #"{"is":"stalled","from":"Mac"}"#)
    tell(m, #"{"is":"interrupted","from":"Mac","text":"gone"}"#)
    check(m.lost == "Mac" && m.stage.lost && heard == [.back] && pulls.last == 0 && m.weight == 0, "said and heard once")
    check(m.title == "Lost the connection to Mac" && m.status.hasPrefix("Nothing is lost") && m.receiving, "and plain to see")
    for _ in 0..<90 { m.stage.step(1.0 / 60) }
    check(m.stage.lit < 0.6, "the globe dims")
    tell(m, #"{"is":"receiving","from":"Mac","done":41,"total":100}"#)
    for _ in 0..<90 { m.stage.step(1.0 / 60) }
    check(m.lost.isEmpty && m.status.hasPrefix("Back on") && m.stage.lit > 0.95 && heard == [.back], "and it comes back")
}

/// A party changes who Send is for, and leaves nothing behind.
@MainActor
func partying() {
    func tell(_ m: Model, _ json: String) { m.heard(try! JSONDecoder().decode(Event.self, from: Data(json.utf8))) }
    let m = Model()
    let mac = #"{"id":"m","name":"Mac","near":true,"phone":false,"guest":false,"by":null}"#
    let ann = #"{"id":"a","name":"Ann","near":true,"phone":true,"guest":true,"by":null}"#
    let ben = #"{"id":"b","name":"Ben","near":true,"phone":true,"guest":true,"by":"Ann"}"#
    func here(_ all: [String]) { tell(m, #"{"is":"devices","paired":[\#(all.joined(separator: ","))],"others":[]}"#) }
    here([mac])
    check(m.who == "Mac" && !m.party, "no party yet")
    tell(m, #"{"is":"party","on":true,"invites":true}"#)
    check(m.party && m.toParty && m.target == nil, "an empty party has nobody to send to")
    here([mac, ann, ben])
    tell(m, #"{"is":"joined","id":"b","name":"Ben","by":"Ann"}"#)
    check(m.note == "Ben is here, invited by Ann." && m.guests.last?.by == "Ann", "it says who let whom in")
    check(m.targets.map(\.id) == ["a", "b"] && m.who == "the party" && m.saved.map(\.id) == ["m"], "Send is for everyone at the party, and only them")
    tell(m, #"{"is":"not_sent","text":"Ann got it. Ben declined.","why":"some","missing":["b"]}"#)
    check(m.who == "Ben" && m.targets.count == 1, "trying again is only for those who missed it")
    m.chooseParty()
    check(m.who == "the party", "everyone can be chosen again")
    m.toggle(m.devices[0])
    check(m.who == "Mac", "and so can one device")
    tell(m, #"{"is":"party","on":true,"invites":false}"#)
    check(!m.invites && !m.toParty, "turning off invitations changes nothing else")
    tell(m, #"{"is":"party","on":false,"invites":true}"#)
    here([mac])
    check(!m.party && m.guests.isEmpty && m.who == "Mac", "it all goes away when the party ends")
    m.chooseParty()
    check(!m.toParty, "a party that is over can't be chosen")
}

Task { @MainActor in
    do { try await run() } catch { check(false, "\(error)") }
    print("All good.")
    exit(0)
}
dispatchMain()
