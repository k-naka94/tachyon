import SwiftUI

/// Everything about other devices: the saved ones, and the ways to add one.
struct Pairing: View {
    let model: Model
    @Binding var name: String
    var copy: (String) -> Void
    @State private var at = ""
    @State private var typed = ""
    @State private var sure: String?
    @FocusState private var typing: Bool

    private var ready: Bool { !model.joining && !at.isEmpty && typed.count > 11 }

    var body: some View {
        Group {
            switch model.page {
            case .list: list
            case .scan: scan
            case .codes: codes
            case .party: party
            }
        }
        .foregroundStyle(.white)
        .padding(22)
        .onAppear(perform: choose)
        .onChange(of: model.strangers) { choose() }
        .onChange(of: model.page) { sure = nil; typed = "" }
    }

    private func top(_ title: String) -> some View {
        HStack {
            Text(title).font(.system(size: 21, weight: .semibold))
            Spacer()
            Button { model.pairing = false } label: { Image(systemName: "xmark") }.buttonStyle(RoundGlass()).accessibilityLabel("Close")
        }
    }

    private var back: some View {
        Button("Back") { model.turnTo(.list) }.buttonStyle(Glass()).frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: saved devices

    private var list: some View {
        VStack(alignment: .leading, spacing: 14) {
            top("Devices")
            quiet(model.saved.isEmpty ? "Nothing is paired yet. You only pair each device once, and it's saved only on this device." : "Paired devices are saved only on this device.")
            if !model.saved.isEmpty {
                // Long lists scroll, so the card always fits the window.
                let rows = VStack(spacing: 0) {
                    ForEach(model.saved) { device in row(device) }
                    line
                }
                if model.saved.count > 4 { ScrollView { rows }.frame(height: 265) } else { rows }
            }
            heading(model.saved.isEmpty ? "Add one" : "Add another")
            #if os(macOS)
            HStack(spacing: 8) {
                Button { model.turnTo(.scan) } label: { Text("Pair an iPhone").frame(maxWidth: .infinity) }.buttonStyle(Glass(main: true))
                Button { model.turnTo(.codes) } label: { Text("Mac, Linux or Android").frame(maxWidth: .infinity) }.buttonStyle(Glass())
            }
            Button { model.turnTo(.party) } label: { Text(model.party ? "Show the party" : "Start a party").frame(maxWidth: .infinity) }.buttonStyle(Glass())
            if !model.party { quiet("For friends who are only here today. They join with their camera and are forgotten when it ends.") }
            #else
            Button { model.turnTo(.codes) } label: { Text("Pair a device").frame(maxWidth: .infinity) }.buttonStyle(Glass(main: true))
            #endif
            wrong
            Text(verbatim: "Tachyon \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.system(size: 13)).foregroundStyle(Color(hex: 0xa29bb2))
        }
    }

    private func row(_ device: Device) -> some View {
        let asking = sure == device.id
        return VStack(spacing: 0) {
            line
            HStack(spacing: 12) {
                Dot(tint: device.tint, near: device.near)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: device.name).font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: asking ? "Needs a new code to connect again." : (device.tag.map { "\($0), " } ?? "") + (device.isElsewhere ? "At the party, in its browser" : device.near ? "Ready" : "Not open right now"))
                        .font(.system(size: 12)).foregroundStyle(Color(hex: asking ? 0xffb4c0 : 0xb7b0c6)).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Button(asking ? "Yes, remove" : "Remove") {
                    if asking { model.forget(device); sure = nil } else { sure = device.id }
                }
                .buttonStyle(Glass()).fixedSize().accessibilityLabel("\(asking ? "Yes, remove" : "Remove") \(device.name)")
            }
            .padding(.vertical, 7)
        }
    }

    // MARK: an iPhone

    private var scan: some View {
        VStack(alignment: .leading, spacing: 14) {
            top("Pair an iPhone")
            if model.joined.isEmpty { quiet("Point the iPhone's camera at this code and tap the link that appears. Several iPhones can scan it at the same time.") }
            else { joined("Paired with \(model.joined). Scan with the next iPhone, or close this.") }
            if model.invite.isEmpty {
                if model.problem.isEmpty { quiet("This code has expired. Go back and show a new one.") }
            } else {
                ScanCode(rows: model.invite).frame(width: 300, height: 300).frame(maxWidth: .infinity)
                quiet("Tachyon already on that iPhone? Open it there, tap ▾ and then Add a computer.")
                quiet("Needs the same network and iOS 26.4 or newer.")
            }
            wrong
            back
        }
    }

    // MARK: a party

    /// The code to join on the left, and who is here on the right.
    private var party: some View {
        VStack(alignment: .leading, spacing: 16) {
            top("Party")
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    if !model.partyCode.isEmpty { ScanCode(rows: model.partyCode).frame(width: 290, height: 290) }
                    if model.problem.isEmpty { quiet("Friends on this Wi-Fi point their phone's camera at this. They need iOS 26.4 or newer, or Chrome on Android.") }
                    wrong
                }
                .frame(width: 290)
                VStack(alignment: .leading, spacing: 12) {
                    let here = model.guests + model.crowd.filter { !$0.isGuest }, n = here.filter(\.near).count
                    heading(n == 1 ? "1 phone is here" : n == 0 ? "Nobody is here yet" : "\(n) phones are here")
                    ScrollView { VStack(spacing: 0) { ForEach(here) { guest($0) } } }.frame(height: 212)
                    line
                    Toggle("Friends can invite others", isOn: Binding { model.invites } set: { model.letGuestsInvite($0) })
                        .toggleStyle(PurpleSwitch()).font(.system(size: 15))
                }
            }
            HStack {
                Button("End the party") { model.endParty() }.buttonStyle(Glass())
                Spacer()
                Button("Done") { model.pairing = false }.buttonStyle(Glass(main: true))
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if !Task.isCancelled { model.freshPartyCode() }
            }
        }
    }

    private func guest(_ guest: Device) -> some View {
        let about = [guest.tag, guest.by.map { "Invited by \($0)" }, guest.isGuest && guest.known != true ? nil : "Yours", guest.near ? nil : "Away, and about to leave"].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            Dot(tint: guest.tint, near: guest.near)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: guest.name).font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if !about.isEmpty { Text(verbatim: about).font(.system(size: 12)).foregroundStyle(Color(hex: 0xb7b0c6)).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: 4)
            if guest.isGuest { Button("Remove") { model.forget(guest) }.buttonStyle(Glass()).fixedSize().accessibilityLabel("Remove \(guest.name)") }
        }
        .frame(height: 50)
    }

    // MARK: everything else

    private var codes: some View {
        VStack(alignment: .leading, spacing: 14) {
            top("Pair a device")
            quiet("Show a code on one device and type it on the other.")

            heading("Show a code here")
            if model.code.isEmpty {
                Button("Show code") { model.showCode() }.buttonStyle(Glass())
            } else {
                HStack(spacing: 12) {
                    Text(verbatim: model.code).font(.system(size: 28, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
                    Button("Copy") { copy(model.code) }.buttonStyle(Glass())
                }
                if !model.joined.isEmpty { joined("Paired with \(model.joined). Type it on the next device, or close this.") }
                quiet("Works for 5 minutes, for as many devices as you like." + (model.address.isEmpty ? "" : " If that device asks for an address, it's \(model.address)."))
            }
            #if os(iOS)
            HStack(spacing: 8) {
                quiet("Others see it as").fixedSize()
                field("Name", $name)
            }
            #endif
            line

            heading("Type a code from another device")
            if !model.strangers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.strangers) { other in
                            Button(other.name) { at = other.at; typing = true }.buttonStyle(Glass(main: at == other.at))
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                field("192.168.1.20", $at).frame(width: 148)
                field("Code", $typed).focused($typing).onSubmit(go)
            }
            wrong
            HStack(spacing: 8) {
                Spacer(minLength: 8)
                Button("Back") { model.turnTo(.list) }.buttonStyle(Glass())
                Button(model.joining ? "Pairing" : "Pair", action: go).buttonStyle(Glass(main: true)).disabled(!ready)
            }
        }
    }

    private func go() { if ready { model.join(at: at, code: typed) } }
    private func choose() {
        let showing = model.strangers.filter(\.pairing)
        if at.isEmpty, showing.count == 1 { at = showing[0].at }
    }
    @ViewBuilder private var wrong: some View {
        if !model.problem.isEmpty {
            Text(verbatim: model.problem).font(.system(size: 14)).foregroundStyle(Color(hex: 0xffb4c0)).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var line: some View { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }
    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 15, weight: .semibold)) }
    private func quiet(_ text: String) -> some View { Text(verbatim: text).font(.system(size: 14)).foregroundStyle(Color(hex: 0xcfc8dd)).fixedSize(horizontal: false, vertical: true) }
    private func joined(_ text: String) -> some View { Text(verbatim: text).font(.system(size: 14, weight: .medium)).foregroundStyle(Color(hex: 0xcdbcf7)).fixedSize(horizontal: false, vertical: true) }
    private func field(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text)
            .textFieldStyle(.plain).font(.system(size: 16)).autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(.horizontal, 12).frame(height: 44)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
    }
}

/// A switch in the app's own purple, the same on every system.
private struct PurpleSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label.foregroundStyle(Color(hex: 0xf4f1fa))
                Spacer()
                Capsule().fill(Color(hex: configuration.isOn ? 0x8a5ce6 : 0x3a3446)).frame(width: 46, height: 26)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) { Circle().fill(.white).padding(3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).animation(.easeOut(duration: 0.14), value: configuration.isOn)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// The code an iPhone scans, drawn around a black hole. Its squares touch, because
/// cameras read those more reliably than round dots. It stays dark on light, keeps its
/// three corner marks, and has enough spare squares to lose the ones under the globe.
struct ScanCode: View {
    let rows: [String]

    var body: some View {
        Canvas { context, size in
            let n = rows.count
            guard n > 20 else { return }
            let d = size.width / CGFloat(n + 7), edge = d * 3.5, mid = CGPoint(x: size.width / 2, y: size.width / 2), hole = d * 5.6
            var dots = Path()
            for (y, row) in rows.enumerated() {
                for (x, c) in row.enumerated() where c == "1" {
                    if (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7) { continue }
                    let p = CGPoint(x: edge + (CGFloat(x) + 0.5) * d, y: edge + (CGFloat(y) + 0.5) * d)
                    if hypot(p.x - mid.x, p.y - mid.y) < hole { continue }
                    dots.addRoundedRect(in: CGRect(x: p.x - d * 0.51, y: p.y - d * 0.51, width: d * 1.02, height: d * 1.02), cornerSize: CGSize(width: d * 0.2, height: d * 0.2))
                }
            }
            let ink = Gradient(stops: [.init(color: Color(hex: 0x6a35cf), location: 0), .init(color: Color(hex: 0x43208c), location: 0.45), .init(color: Color(hex: 0x1d0d45), location: 1)])
            context.fill(dots, with: .radialGradient(ink, center: mid, startRadius: hole, endRadius: size.width * 0.62))

            // The corner marks.
            for (x, y) in [(0, 0), (n - 7, 0), (0, n - 7)] {
                let px = edge + CGFloat(x) * d, py = edge + CGFloat(y) * d
                context.stroke(Path(roundedRect: CGRect(x: px + d / 2, y: py + d / 2, width: d * 6, height: d * 6), cornerRadius: d * 1.5), with: .color(Color(hex: 0x34176f)), lineWidth: d)
                context.fill(Path(roundedRect: CGRect(x: px + d * 2, y: py + d * 2, width: d * 3, height: d * 3), cornerRadius: d * 1.2), with: .color(Color(hex: 0x12072e)))
            }

            // The globe in the middle, with the near side of its ring in front.
            let r = d * 3.2
            context.translateBy(x: mid.x, y: mid.y)
            context.rotate(by: .radians(-0.18))
            let rings: [(wide: CGFloat, line: CGFloat, far: UInt32, near: UInt32)] = [(1.62, 0.5, 0xc9b3f6, 0xc9b3f6), (1.5, 0.34, 0x9468e6, 0xa57df0), (1.36, 0.3, 0x6a35cf, 0x7a45dd)]
            for ring in rings {
                context.stroke(Path(ellipseIn: CGRect(x: -r * ring.wide, y: -r * ring.wide * 0.36, width: r * ring.wide * 2, height: r * ring.wide * 0.72)), with: .color(Color(hex: ring.far)), lineWidth: d * ring.line)
            }
            let globe = Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
            context.fill(globe, with: .color(Color(hex: 0x07030f)))
            context.stroke(globe, with: .color(Color(hex: 0x8a58e6)), lineWidth: d * 0.55)
            for ring in rings {
                var front = Path()
                for a in 0...32 {
                    let t = CGFloat.pi * CGFloat(a) / 32, p = CGPoint(x: cos(t) * r * ring.wide, y: sin(t) * r * ring.wide * 0.36)
                    if a == 0 { front.move(to: p) } else { front.addLine(to: p) }
                }
                context.stroke(front, with: .color(Color(hex: ring.near)), lineWidth: d * ring.line)
            }
        }
        .background(Color(hex: 0xf4effd), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .light)
        .accessibilityLabel("Code for the iPhone to scan")
    }
}
