import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Home: View {
    #if os(macOS)
    static let reveal = "Show in Finder"
    #else
    static let reveal = "Show in Files"
    #endif

    let desk: Desk
    @State private var picking = false
    @State private var dropping = false
    @State private var choosing = false
    @State private var swapping = false
    @State private var photos = false
    @State private var picks: [PhotosPickerItem] = []
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.scenePhase) private var phase

    private var model: Model { desk.model }
    private var stage: Stage { model.stage }

    var body: some View {
        window
            .preferredColorScheme(.dark)
            .tint(Color(hex: 0xb9a2ee))
            .onAppear {
                stage.calm = calm; desk.hum(phase == .active)
                // For the build's own screenshots: open -a Tachyon --args -show scan
                if let page = UserDefaults.standard.string(forKey: "show") { if page == "pick" { picking = true } else { model.pairing = true; if page == "scan" { model.turnTo(.scan) }; if page == "party" { model.turnTo(.party) } } }
            }
            .onChange(of: calm) { stage.calm = calm }
            .onChange(of: phase) { desk.moved(to: phase) }
            .onChange(of: model.busy) { desk.busyChanged(); desk.hum(phase == .active) }
            .onChange(of: model.weight) { desk.hum(phase == .active) }
            .onOpenURL { url in desk.take([url]) }
    }

    /// The window with everything that can open over it.
    private var window: some View {
        @Bindable var desk = desk
        @Bindable var model = desk.model
        return layout
        .photosPicker(isPresented: $photos, selection: $picks, maxSelectionCount: desk.swapping ? 1 : nil, matching: nil, preferredItemEncoding: .current)
        .onChange(of: picks) {
            guard !picks.isEmpty else { return }
            let chosen = picks
            picks = []
            desk.take(chosen)
        }
        #if os(iOS)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: !swapping) { result in
            guard case .success(let urls) = result else { return }
            if swapping { desk.swap(urls) } else { desk.take(urls) }
        }
        .fileDialogDefaultDirectory(swapping ? model.shown.map { URL(fileURLWithPath: $0.item.path).deletingLastPathComponent() } : nil)
        .sheet(isPresented: $model.pairing) {
            ScrollView { Pairing(model: model, name: $desk.name, copy: desk.copy) }
                .background(Color(hex: 0x1c1628)).presentationDetents([.large]).preferredColorScheme(.dark)
        }
        #else
        .background(WindowSetup(desk: desk, swap: swap))
        #endif
    }

    private var layout: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                scene(space.safeAreaInsets.top)
                bar(space.size.width >= 620).padding(.bottom, max(0, space.safeAreaInsets.bottom - 12))
                    .background(Color(hex: 0x0b0a0f, 0.85))
                    .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }
            }
            .ignoresSafeArea(.container)
        }
        .background { back.ignoresSafeArea() }
        .overlay {
            if let shown = model.shown {
                GeometryReader { space in
                    Preview(model: model, shown: shown, swap: swap, reveal: { desk.reveal([shown.item.path]) })
                        .transition(.scale(scale: 0.18, anchor: UnitPoint(x: model.shownFrom.x / max(1, space.size.width), y: model.shownFrom.y / max(1, space.size.height))).combined(with: .opacity))
                }
            }
        }
        .animation(calm ? nil : .easeOut(duration: 0.24), value: model.shown != nil)
    }

    @ViewBuilder
    private var back: some View {
        #if os(macOS)
        if solid { Color(hex: 0x0a0a0b) } else { Frost() }
        #else
        Color(hex: 0x0a0a0b)
        #endif
    }

    private var glass: Bool {
        #if os(macOS)
        !solid
        #else
        false
        #endif
    }

    // MARK: the globe

    private func scene(_ top: CGFloat) -> some View {
        GeometryReader { space in
            ZStack {
                Globe(stage: stage, glass: glass, asleep: phase == .background)
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { model.tap(at: $0.location) })
                    #if os(iOS)
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { stage.pointer = $0.location }.onEnded { _ in stage.pointer = nil })
                    #endif
                Floating(model: model, files: desk.files)
            }
            .onContinuousHover { hover in
                if case .active(let point) = hover { stage.pointer = point } else { stage.pointer = nil }
            }
            .onAppear { fit(space.size) }
            .onChange(of: space.size) { fit(space.size) }
        }
        .overlay(alignment: .top) { above(top) }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0x5a2fb0, 0.07))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: 0xb9a2ee), lineWidth: 2))
                    .padding(8).allowsHitTesting(false)
            }
        }
        #if os(macOS)
        .overlay {
            if model.pairing {
                Color.black.opacity(0.001).onTapGesture { model.pairing = false }
                Pairing(model: model, name: .constant(""), copy: desk.copy).frame(width: model.page == .party ? 680 : 440).card()
            }
        }
        #endif
        .onDrop(of: [.fileURL, .image, .movie, .data, .plainText], isTargeted: $dropping) { providers, point in
            desk.take(providers, at: point)
            return true
        }
        .clipped()
    }

    private func fit(_ size: CGSize) { stage.width = max(200, size.width); stage.height = max(200, size.height) }

    private var atParty: Bool { model.pairing && model.page == .party }

    private func above(_ top: CGFloat) -> some View {
        ZStack(alignment: .top) {
            let words = dropping ? "Let go to drop it in" : model.title
            // In a small window it goes under the buttons at the top instead of behind them.
            let low = stage.width < (model.party ? 940 : 760)
            if !words.isEmpty {
                Text(verbatim: words).font(.system(size: 24, weight: .semibold)).foregroundStyle(Color(hex: 0xf6f3fc))
                    .multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, low ? 20 : 64).padding(.top, low ? 50 : 12).allowsHitTesting(false)
            }
            if model.parts.count > 1, model.offer == nil, !model.pairing { parts.padding(.top, words.isEmpty ? 2 : low ? 92 : 56).allowsHitTesting(false) }
            HStack {
                Spacer()
                if model.party { Button(model.crowd.isEmpty ? "Party" : "Party, \(model.crowd.count)") { model.showParty() }.buttonStyle(Glass(main: true)) }
                Button("Devices") { model.pairing.toggle() }.buttonStyle(Glass())
                Button { desk.sound.on.toggle() } label: { Image(systemName: desk.sound.on ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.system(size: 14)) }
                    .buttonStyle(RoundGlass()).accessibilityLabel("Sounds").accessibilityValue(desk.sound.on ? "On" : "Off")
            }
            .padding(.horizontal, 14)
            // The party card is wide enough to reach them in a small window.
            .opacity(atParty ? 0 : 1).disabled(atParty).accessibilityHidden(atParty)
            if let offer = model.offer { ask(offer).padding(.horizontal, 12) }
        }
        .padding(.top, max(14, top + 4))
    }

    /// One line for each device, when sending to several.
    private var parts: some View {
        VStack(spacing: 6) {
            ForEach(model.parts.prefix(6)) { part in
                HStack(spacing: 10) {
                    Dot(tint: model.devices.first { $0.id == part.id }?.tint, near: true)
                    Text(verbatim: part.name).foregroundStyle(Color(hex: 0xf4f1fa)).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(part.word).monospacedDigit().foregroundStyle(Color(hex: part.failed ? 0xffb4c0 : 0xcdbcf7)).fixedSize()
                }
                .font(.system(size: 14)).lineLimit(1).padding(.horizontal, 13).frame(width: 250, height: 34)
                .background(Color(hex: 0x17121f, 0.9), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            if model.parts.count > 6 { Text("and \(model.parts.count - 6) more").font(.system(size: 13)).foregroundStyle(Color(hex: 0xcfc8dd)) }
        }
    }

    private func ask(_ offer: Event) -> some View {
        VStack(spacing: 8) {
            if let tint = model.tint(of: offer.from) { Dot(tint: tint, near: true, size: 22) }
            Text(verbatim: "\(offer.from) wants to send").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
            Text(verbatim: Model.about(offer)).font(.system(size: 14)).foregroundStyle(Color(hex: 0xcfc8dd)).lineLimit(4)
            HStack(spacing: 10) {
                Button { model.decide(false) } label: { Text("Decline").frame(maxWidth: .infinity) }.buttonStyle(Glass())
                Button { model.decide(true) } label: { Text(model.passing ? "Accept and send" : "Accept").frame(maxWidth: .infinity) }.buttonStyle(Glass(main: true)).disabled(model.passing && model.passTo.isEmpty)
            }.padding(.top, 8)
            if model.passing { passing }
            else if !model.others.isEmpty { Button { model.passOn() } label: { Text("Accept and pass on").frame(maxWidth: .infinity) }.buttonStyle(Glass()) }
        }
        .multilineTextAlignment(.center)
        .padding(20).frame(maxWidth: 380).card()
    }

    /// Who else gets it.
    private var passing: some View {
        VStack(spacing: 2) {
            HStack {
                Text("Who else gets it?").font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                Spacer(minLength: 8)
                if model.others.count > 1 { Button(model.passTo.count == model.others.count ? "None" : "Everyone") { model.passAll() }.buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(Color(hex: 0xcdbcf7)) }
            }.padding(.top, 6)
            let rows = VStack(spacing: 2) {
                ForEach(model.others) { device in
                    let on = model.passTo.contains(device.id)
                    Button { model.pass(device.id) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(Color(hex: on ? 0xa07bf0 : 0x8f889e))
                            Dot(tint: device.tint, near: true)
                            Text(verbatim: device.name).font(.system(size: 15)).foregroundStyle(Color(hex: 0xf4f1fa)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 38).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Also send to \(device.name)").accessibilityValue(on ? "On" : "Off")
                }
            }
            if model.others.count > 5 { ScrollView { rows }.frame(height: 210) } else { rows }
        }
    }

    // MARK: the bar

    private func add() {
        swapping = false
        #if os(macOS)
        desk.take(Desk.choose(several: true, in: nil))
        #else
        choosing = true
        #endif
    }

    private func swap() {
        guard let shown = model.shown, shown.mine else { return }
        #if os(macOS)
        desk.swap(Desk.choose(several: false, in: desk.folder(of: shown.item)))
        #else
        if desk.folder(of: shown.item) == nil, ["photo", "video"].contains(shown.item.group) { desk.swapping = true; photos = true }
        else { swapping = true; choosing = true }
        #endif
    }

    private var status: some View {
        Text(verbatim: model.status).font(.system(size: 14)).monospacedDigit().foregroundStyle(Color(hex: 0xd5cee2))
            .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var adders: some View {
        #if os(macOS)
        Button("Add files", action: add).buttonStyle(Glass()).disabled(stage.phase == .flight)
        if model.arrived.isEmpty { Button("Add folder") { swapping = false; desk.take(Desk.choose(several: true, in: nil, files: false)) }.buttonStyle(Glass()).disabled(stage.phase == .flight) }
        if model.arrived.isEmpty { Button("Paste") { desk.paste() }.buttonStyle(Glass()).disabled(stage.phase == .flight) }
        #else
        Menu {
            Button { desk.swapping = false; photos = true } label: { Label("Photos and videos", systemImage: "photo.on.rectangle") }
            Button(action: add) { Label("Files and folders", systemImage: "folder") }
            Button { desk.paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
        } label: { Image(systemName: "plus").font(.system(size: 18, weight: .semibold)) }
            .menuStyle(.button).buttonStyle(Glass()).disabled(stage.phase == .flight).accessibilityLabel("Add")
        #endif
    }

    @ViewBuilder
    private func actions(_ wide: Bool) -> some View {
        if stage.phase == .flight {
            Button { model.cancel() } label: { Text("Cancel").frame(maxWidth: wide ? .infinity : nil) }.buttonStyle(Glass()).disabled(stage.answer == .no || model.percent >= 100)
        } else if !model.arrived.isEmpty {
            #if os(iOS)
            if desk.hasPhotos { Button { desk.savePhotos() } label: { Text("Save to Photos").frame(maxWidth: .infinity) }.buttonStyle(Glass(main: true)) }
            #endif
            Button { desk.reveal(model.arrived) } label: { Text(Self.reveal).frame(maxWidth: wide ? .infinity : nil) }.buttonStyle(Glass())
            Button("Clear") { model.putAway(); desk.tidy() }.buttonStyle(Glass())
        } else {
            sender(wide)
            choose
        }
    }

    private func sender(_ wide: Bool) -> some View {
        let again = !model.arrived.isEmpty
        return Button { model.target == nil ? model.meet() : again ? model.sendOn() : model.send() } label: {
            Text(verbatim: model.target == nil ? model.toParty ? "Invite friends" : "Pair a device" : "Send to \(model.who)").truncationMode(.middle).frame(maxWidth: wide ? (.infinity) : again ? 170 : 200).fixedSize(horizontal: !wide, vertical: false)
        }
        .buttonStyle(Glass(main: true)).disabled(model.target != nil && !(again ? !model.receiving : model.canSend))
    }

    @ViewBuilder
    private var choose: some View {
        if !model.devices.isEmpty {
            Button { picking.toggle() } label: { Image(systemName: "chevron.down") }
                .buttonStyle(Glass()).fixedSize().accessibilityLabel("Choose a device")
                .popover(isPresented: $picking, arrowEdge: .top) {
                    Chooser(model: model, close: { picking = false }).presentationCompactAdaptation(.popover)
                }
        }
    }

    @ViewBuilder
    private func bar(_ wide: Bool) -> some View {
        // What arrived can go straight back into the globe.
        let again = stage.phase == .hold && !model.arrived.isEmpty && model.arrivedAll
        if wide {
            HStack(spacing: 8) {
                adders
                status
                actions(false)
                if again { sender(false); choose }
            }.padding(.horizontal, 14).frame(height: 70)
        } else {
            VStack(spacing: 10) {
                status
                if stage.phase == .hold, !model.arrived.isEmpty {
                    HStack(spacing: 8) { actions(false) }
                    if again { HStack(spacing: 8) { sender(true); choose } }
                } else { HStack(spacing: 8) { adders; actions(true) } }
            }.padding(.horizontal, 14).padding(.vertical, 12)
        }
    }
}

/// Chooses who to send to: a name for only that one, the circles for several.
private struct Chooser: View {
    let model: Model
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.devices.count > 1 {
                Text("Choose a name to send only there, or the circles to send to several.")
                    .font(.system(size: 13)).foregroundStyle(Color(hex: 0xb7b0c6)).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.bottom, 6)
            }
            if model.party { everyone }
            let rows = VStack(spacing: 2) { ForEach(model.choices) { row($0) } }
            if model.devices.count > 6 { ScrollView { rows }.frame(height: 290) } else { rows }
            Button { close(); model.pairing = true } label: { Text("Manage devices").foregroundStyle(Color(hex: 0xcdbcf7)).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).padding(.horizontal, 8).contentShape(Rectangle()) }.buttonStyle(.plain)
        }
        .font(.system(size: 15)).padding(12).frame(width: 300).background(Color(hex: 0x1c1628)).preferredColorScheme(.dark)
    }

    private var everyone: some View {
        Button { model.chooseParty(); close() } label: {
            HStack(spacing: 10) {
                Image(systemName: model.toParty ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(Color(hex: model.toParty ? 0xa07bf0 : 0x8f889e)).frame(width: 36)
                Text("Everyone at the party").fontWeight(.medium).foregroundStyle(Color(hex: 0xf4f1fa))
                Spacer(minLength: 6)
                Text("\(model.crowd.count)").font(.system(size: 12)).foregroundStyle(Color(hex: 0xcdbcf7)).padding(.trailing, 6)
            }
            .frame(maxWidth: .infinity, minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ device: Device) -> some View {
        let chosen = !model.toParty && model.to.contains(device.id)
        return HStack(spacing: 4) {
            if model.devices.count > 1 {
                Button { model.toggle(device) } label: {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(Color(hex: chosen ? 0xa07bf0 : 0x8f889e)).frame(width: 36, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Send to \(device.name)").accessibilityValue(chosen ? "On" : "Off")
            }
            Button { model.choose(device); close() } label: {
                HStack(spacing: 10) {
                    Dot(tint: device.tint, near: device.near)
                    Text(verbatim: device.name).foregroundStyle(Color(hex: 0xf4f1fa)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(verbatim: device.near ? device.tag ?? "Ready" : "Not open").font(.system(size: 12)).foregroundStyle(Color(hex: device.near ? 0xcdbcf7 : 0x8f889e))
                }
                .frame(maxWidth: .infinity, minHeight: 40).padding(.horizontal, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
