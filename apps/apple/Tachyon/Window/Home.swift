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
    @State private var dropping = false
    @State private var choosing = false
    @State private var swapping = false
    @State private var photos = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var unpairing: Device?
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.scenePhase) private var phase

    private var model: Model { desk.model }
    private var stage: Stage { model.stage }

    var body: some View {
        window
            .preferredColorScheme(.dark)
            .tint(Color(hex: 0xb9a2ee))
            .onAppear { stage.calm = calm; desk.hum(phase == .active) }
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
        .confirmationDialog("Unpair \(unpairing?.name ?? "")?", isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } }), titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { if let unpairing { model.forget(unpairing) } }
        } message: { Text("You would need a new code to send to it again.") }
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
                Pairing(model: model, name: .constant(""), copy: desk.copy).frame(width: 440).card()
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

    private func above(_ top: CGFloat) -> some View {
        ZStack(alignment: .top) {
            let words = dropping ? "Let go to drop it in" : model.title
            if !words.isEmpty {
                Text(verbatim: words).font(.system(size: 24, weight: .semibold)).foregroundStyle(Color(hex: 0xf6f3fc))
                    .multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 64).padding(.top, 12).allowsHitTesting(false)
            }
            HStack {
                Spacer()
                Button { desk.sound.on.toggle() } label: { Image(systemName: desk.sound.on ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.system(size: 14)) }
                    .buttonStyle(RoundGlass()).accessibilityLabel("Sounds").accessibilityValue(desk.sound.on ? "On" : "Off")
            }.padding(.horizontal, 14)
            if let offer = model.offer { ask(offer).padding(.horizontal, 12) }
        }
        .padding(.top, max(14, top + 4))
    }

    private func ask(_ offer: Event) -> some View {
        VStack(spacing: 8) {
            Text(verbatim: "\(offer.from) wants to send").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
            Text(verbatim: Model.about(offer)).font(.system(size: 14)).foregroundStyle(Color(hex: 0xcfc8dd)).lineLimit(4)
            HStack(spacing: 10) {
                Button { model.decide(false) } label: { Text("Decline").frame(maxWidth: .infinity) }.buttonStyle(Glass())
                Button { model.decide(true) } label: { Text("Accept").frame(maxWidth: .infinity) }.buttonStyle(Glass(main: true))
            }.padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(20).frame(maxWidth: 380).card()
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
        Button("Paste") { desk.paste() }.buttonStyle(Glass()).disabled(stage.phase == .flight)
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
            Button { model.target == nil ? model.pairing = true : model.send() } label: {
                Text(verbatim: model.target.map { "Send to \($0.name)" } ?? "Pair a device").truncationMode(.middle).frame(maxWidth: wide ? .infinity : 200).fixedSize(horizontal: !wide, vertical: false)
            }
            .buttonStyle(Glass(main: true)).disabled(model.target != nil && !model.canSend)
            if !model.devices.isEmpty {
                Menu {
                    ForEach(model.devices) { device in
                        Button { model.to = device.id } label: {
                            if device.id == model.to { Label(device.near ? device.name : "\(device.name) (not seen)", systemImage: "checkmark") }
                            else { Text(verbatim: device.near ? device.name : "\(device.name) (not seen)") }
                        }
                    }
                    Divider()
                    Button("Pair another device") { model.pairing = true }
                    Menu("Unpair") { ForEach(model.devices) { device in Button(device.name) { unpairing = device } } }
                } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.button)
                    .menuIndicator(.hidden).buttonStyle(Glass()).fixedSize().accessibilityLabel("Choose a device")
            }
        }
    }

    @ViewBuilder
    private func bar(_ wide: Bool) -> some View {
        if wide {
            HStack(spacing: 8) { adders; status; actions(false) }.padding(.horizontal, 14).frame(height: 70)
        } else {
            VStack(spacing: 10) {
                status
                HStack(spacing: 8) { adders; actions(true) }
            }.padding(.horizontal, 14).padding(.vertical, 12)
        }
    }
}
