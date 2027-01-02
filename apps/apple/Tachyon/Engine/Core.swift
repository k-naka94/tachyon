import Foundation

struct Device: Decodable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var near: Bool
    /// Only here for the party, and who let them in if it wasn't this computer.
    var guest: Bool?
    var by: String?
    /// A phone's own color, in words and as "#rrggbb". Computers have none.
    var color: String?
    var tint: String?
    /// Uses the web app.
    var phone: Bool?
    /// For a guest: the same phone is also paired, through another app or browser.
    var known: Bool?
    /// For a paired phone: it is at the party as a guest right now, so it is listed there.
    var elsewhere: Bool?

    var isPhone: Bool { phone == true }
    var isElsewhere: Bool { elsewhere == true }
    var isGuest: Bool { guest == true }
    /// The color in words, for a phone whose owner gave it a name that doesn't say it.
    var tag: String? { color.flatMap { name.hasPrefix($0) ? nil : $0 } }
}

struct Stranger: Decodable, Identifiable, Equatable, Sendable {
    var name: String
    var at: String
    var pairing: Bool
    var id: String { at }
}

/// How one device is doing, when sending to several.
struct Part: Decodable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var state: String
    var percent: Int

    var failed: Bool { !["reaching", "waiting", "sending", "lost", "sent"].contains(state) }
    var word: String {
        switch state {
        case "reaching": "Reaching"
        case "waiting": "Waiting"
        case "sending": "\(percent)%"
        case "lost": "Reconnecting"
        case "sent": "Done"
        case "declined": "Declined"
        case "no_answer": "No answer"
        case "no_space": "No space"
        default: "Couldn't send"
        }
    }
}

/// Something the core says. `crates/bridge/src/lib.rs` lists what each kind carries.
struct Event: Decodable, Sendable {
    var kind = ""
    var id = "", name = "", from = "", text = "", folder = "", code = "", address = "", why = "", who = ""
    var seconds = 0, count = 0, files = 0, topLevel = 0, port = 0
    var offer: UInt64 = 0, done: UInt64 = 0, total: UInt64 = 0, bytes: UInt64 = 0
    var speed: UInt64 = 0, pull = 0.0, rise = 0.0
    var names: [String] = [], rows: [String] = [], places: [String] = []
    var paired: [Device] = [], others: [Stranger] = []
    var parts: [Part] = [], missing: [String] = []
    var on = false, invites = true, by = ""
    var service = "", instance = "", record: [String: String] = [:]

    private enum Key: String, CodingKey {
        case kind = "is", topLevel = "top_level"
        case id, name, who, from, text, folder, code, address, why, seconds, count, files, port
        case offer, done, total, bytes, names, rows, places, paired, others, service, instance, speed, pull, rise, parts, missing, on, invites, by
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        func read<T: Decodable>(_ key: Key, _ into: inout T) { if let value = try? box.decode(T.self, forKey: key) { into = value } }
        kind = try box.decode(String.self, forKey: .kind)
        read(.id, &id); read(.name, &name); read(.from, &from); read(.text, &text); read(.folder, &folder)
        read(.code, &code); read(.address, &address); read(.why, &why); read(.who, &who); read(.seconds, &seconds); read(.count, &count)
        read(.files, &files); read(.topLevel, &topLevel); read(.port, &port); read(.offer, &offer); read(.done, &done)
        read(.total, &total); read(.bytes, &bytes); read(.names, &names); read(.rows, &rows); read(.places, &places); read(.paired, &paired)
        read(.others, &others); read(.service, &service); read(.instance, &instance); read(.text, &record)
        read(.speed, &speed); read(.pull, &pull); read(.rise, &rise)
        read(.parts, &parts); read(.missing, &missing)
        read(.on, &on); read(.invites, &invites); read(.by, &by)
    }
}

/// The shared Rust core: networking, security and files.
final class Core: @unchecked Sendable {
    private final class Ear {
        let hear: @Sendable (Event) -> Void
        init(_ hear: @escaping @Sendable (Event) -> Void) { self.hear = hear }
    }

    private var app: OpaquePointer?
    private let ear: Unmanaged<Ear>

    /// `hear` is called on the core's own threads. Nil if the core could not start.
    init?(settings: URL, folder: URL, name: String, port: Int? = nil, wait: Int? = nil, hear: @escaping @Sendable (Event) -> Void) {
        ear = Unmanaged.passRetained(Ear(hear))
        var config: [String: Any] = ["settings": settings.path, "folder": folder.path, "name": name, "own_discovery": true]
        #if os(macOS)
        config["phones"] = true
        #endif
        if let port { config["port"] = port }
        if let wait { config["wait"] = wait }
        app = tachyon_start(Self.text(config), { context, text in
            guard let context, let text else { return }
            let data = Data(bytes: text, count: strlen(text))
            guard let event = try? JSONDecoder().decode(Event.self, from: data) else { return }
            Unmanaged<Ear>.fromOpaque(context).takeUnretainedValue().hear(event)
        }, ear.toOpaque())
        if app == nil { return nil }
    }

    deinit {
        if let app { tachyon_stop(app) }
        ear.release()
    }

    @discardableResult
    func run(_ command: [String: Any]) -> Bool { tachyon_do(app, Self.text(command)) }

    private static func text(_ value: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
