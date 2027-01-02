import Photos
import PhotosUI
import SwiftUI
import UserNotifications

@main
struct TachyonApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    #endif
    @State private var desk = Desk()

    var body: some Scene {
        #if os(macOS)
        Window("Tachyon", id: "main") {
            Home(desk: desk).frame(minWidth: 720, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Files…") { desk.take(Desk.choose(several: true, in: nil)) }.keyboardShortcut("o")
            }
        }
        #else
        WindowGroup { Home(desk: desk) }
        #endif
    }
}

/// Ties the window to this device: files, sounds, the network and the system's own rules.
@MainActor
@Observable
final class Desk {
    let model = Model()
    let files = Files()
    let sound = Hum()
    /// What other devices call this one.
    var name: String { didSet { UserDefaults.standard.set(name, forKey: "name"); renamed() } }
    /// True while a photo is being picked to take another's place.
    @ObservationIgnored var swapping = false
    @ObservationIgnored private let nearby = Nearby()
    @ObservationIgnored private var active = true
    @ObservationIgnored private var renaming: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private var extra = UIBackgroundTaskIdentifier.invalid
    #else
    @ObservationIgnored private var awake: NSObjectProtocol?
    #endif

    init() {
        #if os(macOS)
        Self.replaceOlder()
        name = Host.current().localizedName ?? "Mac"
        #else
        name = UserDefaults.standard.string(forKey: "name") ?? UIDevice.current.name
        model.stage.touch = true
        #endif
        model.look = { [files] in files.look($0) }
        model.play = { [sound] in sound.play($0) }
        model.pull = { [sound] in sound.pull($0, rise: $1) }
        model.release = { [weak self] in self?.tidy() }
        model.publish = { [nearby] in nearby.announce($0) }
        model.notify = { [weak self] title, text in self?.notify(title, text) }
        nearby.onSeen = { [weak model] key, at, text in MainActor.assumeIsolated { model?.seen(key: key, at: at, text: text) } }
        nearby.onGone = { [weak model] key in MainActor.assumeIsolated { model?.gone(key: key) } }
        nearby.onBlocked = { [weak model] in
            MainActor.assumeIsolated { model?.say("Tachyon can't see your network. Allow it in Settings, under Privacy, Local Network.", briefly: false) }
        }
        start()
    }

    #if os(macOS)
    /// Opening a new version closes an older one that is still open, so only the new one is seen.
    private static func replaceOlder() {
        guard let id = Bundle.main.bundleIdentifier, let mine = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { other in
            guard other != .current, let url = other.bundleURL else { return false }
            // Read fresh, because the app in that place may just have been replaced.
            let theirs = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? "0"
            return theirs.compare(mine, options: .numeric) != .orderedDescending
        }
        others.forEach { $0.terminate() }
        for _ in 0..<30 where others.contains(where: { !$0.isTerminated }) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    }
    #endif

    // MARK: starting and resting

    private func start() {
        let disk = FileManager.default
        let support = disk.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var settings = support.appendingPathComponent("tachyon", isDirectory: true)
        #if os(macOS)
        let folder = disk.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        #else
        let folder = disk.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        try? disk.createDirectory(at: support, withIntermediateDirectories: true)
        let called = name.trimmingCharacters(in: .whitespacesAndNewlines)
        model.start(settings: settings, folder: folder, name: called.isEmpty ? "iPhone" : called)
        // This device's identity must not turn up on another one through a backup.
        var rules = URLResourceValues()
        rules.isExcludedFromBackup = true
        try? settings.setResourceValues(rules)
        #if os(iOS)
        model.folderName = "Files, under Tachyon"
        #endif
    }

    private func rest() { nearby.stop(); model.stop() }

    private func renamed() {
        renaming?.cancel()
        renaming = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, !Task.isCancelled, !self.model.busy, self.model.code.isEmpty else { return }
            self.nearby.stop()
            self.start()
        }
    }

    func moved(to phase: ScenePhase) {
        active = phase == .active
        hum(active)
        #if os(iOS)
        if phase == .active {
            letGo()
            if model.core == nil { start() }
        } else if phase == .background {
            if model.busy {
                // The system allows about half a minute more. What is left carries on later.
                extra = UIApplication.shared.beginBackgroundTask { [weak self] in
                    MainActor.assumeIsolated { self?.rest(); self?.letGo() }
                }
            } else { rest() }
        }
        #endif
    }

    func busyChanged() {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = model.busy
        if !model.busy, extra != .invalid { rest(); letGo() }
        #else
        if model.busy, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Sending or receiving files") }
        else if !model.busy, let held = awake { ProcessInfo.processInfo.endActivity(held); awake = nil }
        #endif
    }

    #if os(iOS)
    private func letGo() {
        guard extra != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extra)
        extra = .invalid
    }
    #endif

    func hum(_ active: Bool) { sound.orbit(audible: active || model.busy, weight: model.weight) }

    private func notify(_ title: String, _ text: String) {
        #if os(macOS)
        if NSApp.isActive { return }
        NSApp.requestUserAttention(.informationalRequest)
        #else
        if active { return }
        #endif
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            guard allowed else { return }
            let note = UNMutableNotificationContent()
            note.title = title
            note.body = text
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: note, trigger: nil))
        }
    }

    // MARK: files

    func take(_ urls: [URL]) { guard !urls.isEmpty else { return }; Task { model.add(await files.take(urls)) } }
    func take(_ providers: [NSItemProvider], at point: CGPoint) { Task { model.add(await files.take(providers), at: point) } }

    func take(_ picks: [PhotosPickerItem]) {
        let swap = swapping
        swapping = false
        model.say(picks.count == 1 ? "Getting it from Photos" : "Getting \(picks.count) from Photos", briefly: false)
        Task {
            let items = await files.take(picks)
            model.say("")
            if swap { model.swapShown(for: items) } else { model.add(items) }
        }
    }

    func swap(_ urls: [URL]) { guard !urls.isEmpty else { return }; Task { model.swapShown(for: await files.take(urls)) } }

    func paste() {
        Task {
            let items = await files.paste()
            if items.isEmpty { model.say("There is nothing to paste yet. Copy something first.") } else { model.add(items) }
        }
    }

    func tidy() { files.release(keeping: model.stage.paths + model.arrived) }

    /// Nil for things that were pasted or came from Photos, which have no folder to go back to.
    func folder(of item: Item) -> URL? {
        let folder = URL(fileURLWithPath: item.path).deletingLastPathComponent()
        return folder.path == Files.pasted.standardizedFileURL.path ? nil : folder
    }

    func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    func reveal(_ paths: [String]) {
        let urls = paths.prefix(50).map { URL(fileURLWithPath: $0) }
        guard let first = urls.first else { return }
        #if os(macOS)
        _ = first
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        #else
        var parts = URLComponents(url: first.deletingLastPathComponent(), resolvingAgainstBaseURL: false)
        parts?.scheme = "shareddocuments"
        if let link = parts?.url { UIApplication.shared.open(link) }
        #endif
    }

    #if os(macOS)
    static func choose(several: Bool, in folder: URL?, files: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        // Without files to choose, the panel still shows them, dimmed.
        panel.canChooseFiles = files
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = several
        panel.prompt = several ? "Add" : "Swap"
        if let folder { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.urls : []
    }
    #else
    private var shots: [Item] { model.stage.landed.map(\.item).filter { $0.group == "photo" || $0.group == "video" } }
    var hasPhotos: Bool { !shots.isEmpty }

    func savePhotos() {
        let all = files.look(model.arrived).filter { $0.group == "photo" || $0.group == "video" }
        Task {
            guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
                return model.say("Allow Tachyon to add photos in Settings first.", briefly: false)
            }
            let saved = await Self.keep(all)
            model.putAway()
            tidy()
            model.say(saved == all.count ? (saved == 1 ? "Saved to Photos." : "Saved \(saved) to Photos.") : "Photos took \(saved) of \(all.count). They are all still in Files.", briefly: saved == all.count)
        }
    }

    /// Photos does this work away from the main thread.
    private nonisolated static func keep(_ items: [Item]) async -> Int {
        var saved = 0
        for item in items {
            let url = URL(fileURLWithPath: item.path), video = item.group == "video"
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: url, options: nil)
                }
                saved += 1
            } catch { NSLog("Photos did not take a file: \(error)") }
        }
        return saved
    }
    #endif
}

#if os(macOS)
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// The desktop behind the window, blurred by the system.
struct Frost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .vibrantDark)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Makes the window see-through, and listens for the keys the window uses.
struct WindowSetup: NSViewRepresentable {
    let desk: Desk
    var swap: () -> Void

    final class Keys {
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
    func makeCoordinator() -> Keys { Keys() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(), desk = desk
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = false
        }
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, event.window === window else { return event }
            // Text fields keep their own keys.
            if window.firstResponder is NSText, event.keyCode != 53 { return event }
            return MainActor.assumeIsolated { Self.press(event, desk.model, paste: desk.paste) } ? nil : event
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}

    @MainActor
    private static func press(_ event: NSEvent, _ model: Model, paste: () -> Void) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if held == .command, event.charactersIgnoringModifiers == "v", !model.pairing, model.shown == nil { paste(); return true }
        guard held.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if model.shown != nil { model.closePreview() } else if model.pairing { model.pairing = false }
            else if model.stage.phase == .flight { model.cancel() } else { return false }
        case 123 where model.shown != nil: model.turn(-1)
        case 124 where model.shown != nil: model.turn(1)
        case 51 where model.shown != nil, 117 where model.shown != nil: model.removeShown()
        default: return false
        }
        return true
    }
}
#endif
