import AVFoundation
import Combine
import MediaPlayer

/// El motor: reproduce tus canciones y las pasa por el ecualizador.
/// Cadena: reproductor → mezclador (convierte formatos) → EQ de 12 filtros → reverb → salida.
final class Audio: ObservableObject {
    @Published var s = Settings() { didSet { apply(); save() } }
    @Published var tracks: [URL] = []
    @Published var currentURL: URL?
    @Published var playing = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var error: String?

    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "alac"]
    static func title(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let input = AVAudioMixerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 12)
    private let reverb = AVAudioUnitReverb()
    private var loadedReverbStyle: ReverbStyle?
    private var file: AVAudioFile?
    private var startFrame: AVAudioFramePosition = 0
    private var token = 0 // cada canción/salto nuevo invalida los avisos de "terminó" de la anterior

    init() {
        if let d = UserDefaults.standard.data(forKey: "settings"),
           let saved = try? JSONDecoder().decode(Settings.self, from: d), saved.bands.count == 10 {
            s = saved
        }
        for n in [player, input, eq, reverb] as [AVAudioNode] { engine.attach(n) }
        for (i, b) in eq.bands.enumerated() {
            b.filterType = i == 0 ? .lowShelf : i == 11 ? .highShelf : .parametric
            b.frequency = i == 0 ? 105 : i == 11 ? 6000 : EQMath.freqs[i - 1]
            b.bandwidth = 1 // 1 octava ≈ Q 1.41
            b.bypass = false
        }
        engine.connect(player, to: input, format: nil)
        engine.connect(input, to: eq, format: nil)
        engine.connect(eq, to: reverb, format: nil)
        engine.connect(reverb, to: engine.mainMixerNode, format: nil)
        apply()
        loadLibrary()
        setupSession()
        setupRemote()
        // ponytail: reloj fijo de 4 veces/seg para la barra de progreso; no cuesta nada
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: ecualizador

    func edit(_ f: (inout Settings) -> Void) { var t = s; f(&t); t.preset = "Personal"; s = t }

    func usePreset(_ name: String, _ p: Preset) {
        var t = s
        t.bands = p.bands; t.bass = p.bass; t.treble = p.treble; t.space = p.space; t.preset = name
        t.reverbStyle = p.reverbStyle
        s = t
    }

    func saveCustom(_ raw: String) {
        let n = String(raw.trimmingCharacters(in: .whitespaces).prefix(40))
        guard !n.isEmpty else { return }
        var t = s
        t.custom[n] = Preset(bands: s.bands, bass: s.bass, treble: s.treble, space: s.space,
                             reverbStyle: s.reverbStyle)
        t.preset = n
        s = t
    }

    func deleteCustom(_ n: String) {
        var t = s
        t.custom[n] = nil
        if t.preset == n { t.preset = "Personal" }
        s = t
    }

    var preamp: Float { s.gain - (s.antiClip ? EQMath.peak(s) : 0) }

    private func apply() {
        for (b, g) in zip(eq.bands, [s.bass] + s.bands + [s.treble]) { b.gain = g }
        eq.globalGain = preamp
        let style = s.reverbStyle ?? .mediumHall
        if loadedReverbStyle != style {
            let factoryPreset: AVAudioUnitReverbPreset
            switch style {
            case .smallRoom: factoryPreset = .smallRoom
            case .mediumHall: factoryPreset = .mediumHall
            case .largeHall: factoryPreset = .largeHall
            case .plate: factoryPreset = .plate
            }
            reverb.loadFactoryPreset(factoryPreset)
            loadedReverbStyle = style
        }
        reverb.wetDryMix = s.space * 0.6
        eq.bypass = !s.on
        reverb.bypass = !s.on || s.space == 0
    }

    private func save() {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "settings") }
    }

    // MARK: biblioteca (las canciones viven en Archivos › En mi iPhone › Pulso)

    func loadLibrary() {
        let all = (try? FileManager.default.contentsOfDirectory(at: Self.docs, includingPropertiesForKeys: nil)) ?? []
        tracks = all.filter { Self.exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // ponytail: copia en el hilo principal; con discos enteros de FLAC tarda un poco, pasar a segundo plano si molesta
    func importFiles(_ urls: [URL]) {
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let dest = Self.docs.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            do { try FileManager.default.copyItem(at: u, to: dest) } catch { self.error = "No se pudo importar \(u.lastPathComponent)" }
        }
        loadLibrary()
    }

    func delete(_ u: URL) {
        if u == currentURL {
            player.stop(); token += 1
            file = nil; currentURL = nil; playing = false; position = 0; duration = 0
            nowPlaying()
        }
        try? FileManager.default.removeItem(at: u)
        loadLibrary()
    }

    // MARK: reproducción

    func play(_ url: URL) {
        do {
            let f = try AVAudioFile(forReading: url)
            player.stop()
            engine.connect(player, to: input, format: f.processingFormat) // destino = mezclador: se puede en marcha
            file = f; currentURL = url
            duration = Double(f.length) / f.processingFormat.sampleRate
            schedule(from: 0)
            play()
        } catch {
            self.error = "No se puede reproducir \(url.lastPathComponent)"
        }
    }

    func play() {
        guard file != nil else { if let u = tracks.first { play(u) }; return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning { try engine.start() }
        } catch {
            self.error = "El audio está ocupado: \(error.localizedDescription)"
            return
        }
        player.play(); playing = true; nowPlaying()
    }

    func pause() { tick(); player.pause(); playing = false; nowPlaying() }
    func toggle() { playing ? pause() : play() }

    func next() {
        guard let u = currentURL, let i = tracks.firstIndex(of: u) else { if let u = tracks.first { play(u) }; return }
        if i + 1 < tracks.count { play(tracks[i + 1]) } else { stopAtStart() }
    }

    func previous() {
        guard position < 3, let u = currentURL, let i = tracks.firstIndex(of: u), i > 0 else { return seek(0) }
        play(tracks[i - 1])
    }

    func seek(_ t: Double) {
        guard let f = file else { return }
        let was = playing
        schedule(from: AVAudioFramePosition(max(0, t) * f.processingFormat.sampleRate))
        position = Double(startFrame) / f.processingFormat.sampleRate
        if was { play() } else { nowPlaying() }
    }

    private func stopAtStart() { schedule(from: 0); playing = false; position = 0; nowPlaying() }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let f = file else { return }
        token += 1
        let t = token
        player.stop()
        startFrame = min(max(0, frame), max(0, f.length - 1))
        let count = AVAudioFrameCount(f.length - startFrame)
        guard count > 0 else { return }
        player.scheduleSegment(f, startingFrame: startFrame, frameCount: count, at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { if self?.token == t { self?.next() } }
        }
    }

    private func tick() {
        guard playing, let f = file else { return }
        let sr = f.processingFormat.sampleRate
        var t = Double(startFrame) / sr
        if let nt = player.lastRenderTime, let pt = player.playerTime(forNodeTime: nt) {
            t += Double(pt.sampleTime) / pt.sampleRate
        }
        position = min(duration, t)
    }

    // MARK: sistema: llamadas, auriculares, pantalla bloqueada

    private func setupSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            if (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                self?.pause()
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            if (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                self?.pause() // se desconectaron los auriculares: no gritar por el altavoz
            }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self else { return } // el motor se detuvo solo (cambio de salida): dejarlo listo donde iba
            let p = self.position
            self.playing = false
            self.seek(p)
        }
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(e.positionTime)
            return .success
        }
    }

    private func nowPlaying() {
        guard let u = currentURL else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: Self.title(u),
            MPMediaItemPropertyArtist: "Pulso EQ",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
    }
}
