import AVFoundation
import Observation

/// The app's sounds: a hum that grows heavier with more in orbit, a layer that builds up during a
/// longer transfer, and a few short notes.
@MainActor
@Observable
final class Hum {
    private typealias Voice = (player: AVAudioPlayerNode, buffer: AVAudioPCMBuffer)
    var on: Bool { didSet { UserDefaults.standard.set(on, forKey: "sound"); if !on { hush() }; tune() } }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var loops: [Voice] = []
    @ObservationIgnored private var notes: [Clip: Voice] = [:]
    @ObservationIgnored private var want: [Float] = [0, 0, 0]
    @ObservationIgnored private let bend = AVAudioUnitVarispeed()
    @ObservationIgnored private var build = (level: 0.0, rise: 0.0)
    @ObservationIgnored private var asked = (audible: false, weight: 0.0)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var quiet = 0

    init() {
        on = UserDefaults.standard.object(forKey: "sound") as? Bool ?? true
        #if os(iOS)
        // Mixes with music, and respects the silent switch.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        #endif
        engine.attach(bend)
        for name in ["orbit-light", "orbit-heavy"] { if let loop = load(name, level: 0) { loops.append(loop) } }
        if let loop = load("pull", level: 0, through: bend) { loops.append(loop) }
        for clip in Clip.allCases { notes[clip] = load(clip.rawValue, level: 0.62) }
        // Headphones going in or out stops the engine.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tune() }
        }
    }

    private func load(_ name: String, level: Float, through effect: AVAudioNode? = nil) -> Voice? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "sounds"),
              let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil else { return nil }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        if let effect {
            engine.connect(player, to: effect, format: buffer.format)
            engine.connect(effect, to: engine.mainMixerNode, format: buffer.format)
        } else { engine.connect(player, to: engine.mainMixerNode, format: buffer.format) }
        player.volume = level
        return (player: player, buffer: buffer)
    }

    private func wake() -> Bool {
        quiet = 0
        if engine.isRunning { return true }
        guard loops.count == want.count else { return false }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        engine.prepare()
        guard (try? engine.start()) != nil, engine.isRunning else { return false }
        for loop in loops {
            loop.player.stop()
            loop.player.volume = 0
            loop.player.scheduleBuffer(loop.buffer, at: nil, options: .loops)
            loop.player.play()
        }
        return true
    }

    private func hush() { for note in notes.values { note.player.stop() } }

    func play(_ clip: Clip) {
        guard on, let note = notes[clip], wake() else { return }
        note.player.scheduleBuffer(note.buffer, at: nil, options: .interrupts)
        note.player.play()
        tick()
    }

    /// `weight` is 0 for an empty orbit and 1 for a full one.
    func orbit(audible: Bool, weight: Double) { asked = (audible, weight); tune() }

    func pull(_ level: Double, rise: Double) {
        if level > 0 { build.rise = rise }
        guard level != build.level else { return }
        build.level = level
        tune()
    }

    private func tune() {
        let orbit = on && asked.audible
        want = [orbit ? Float(1 - asked.weight * 0.6) * 0.17 : 0, orbit ? Float(asked.weight) * 0.20 : 0, on ? Float(build.level) * 0.20 : 0]
        if want != [0, 0, 0], !wake() { return }
        tick()
    }

    /// Glides towards the wanted levels, then rests. The engine stops after a few silent seconds.
    private func tick() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.glide() }
        }
    }

    private func glide() {
        var moving = false
        for (i, loop) in loops.enumerated() {
            let goal = want[i], now = loop.player.volume, next = now + (goal - now) * 0.06
            loop.player.volume = abs(goal - next) < 0.0005 ? goal : next
            if abs(loop.player.volume - goal) > 0.0005 { moving = true }
        }
        // From a fourth below up to its own pitch, like the other versions of the app.
        let goal = Float(0.75 + 0.25 * build.rise), silent = loops.count > 2 && loops[2].player.volume < 0.001
        bend.rate = silent ? goal : bend.rate + (goal - bend.rate) * 0.06
        if moving { quiet = 0; return }
        if want == [0, 0, 0] {
            quiet += 1
            if quiet < 120 { return }
            engine.pause()
        }
        timer?.invalidate()
        timer = nil
    }
}
