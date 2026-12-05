import SwiftUI
import UniformTypeIdentifiers

@main
struct PulsoApp: App {
    @StateObject private var audio = Audio()
    var body: some Scene {
        WindowGroup { ContentView().environmentObject(audio) }
    }
}

func dB(_ v: Float) -> String { (v > 0 ? "+" : "") + String(format: "%.1f dB", v) }
func mmss(_ t: Double) -> String { let s = Int(t); return String(format: "%d:%02d", s / 60, s % 60) }

extension View {
    func card() -> some View {
        padding(16)
            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.08)))
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.caption.weight(.semibold)).tracking(2).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ContentView: View {
    @EnvironmentObject var a: Audio
    @Environment(\.scenePhase) private var phase
    @State private var showLibrary = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.bg.ignoresSafeArea()
            RadialGradient(colors: [Color(red: 0.11, green: 0.08, blue: 0.31), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
                .ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    header
                    VStack(spacing: 10) {
                        SectionTitle(text: "Respuesta · pico \(dB(EQMath.peak(a.s)))")
                        CurveView()
                        HStack(spacing: 0) {
                            ForEach(0..<10, id: \.self) { i in
                                Fader(value: a.s.bands[i], label: EQMath.names[i]) { v in a.edit { $0.bands[i] = v } }
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }.card()
                    VStack(spacing: 12) { SectionTitle(text: "Presets"); PresetBar() }.card()
                    effects.card()
                    reverbControls.card()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 130)
                .opacity(a.s.on ? 1 : 0.45)
                .saturation(a.s.on ? 1 : 0.3)
            }
            PlayerBar(showLibrary: $showLibrary)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showLibrary) { LibraryView() }
        .onChange(of: phase) { _, p in if p == .active { a.loadLibrary() } }
        .alert("Pulso", isPresented: Binding(get: { a.error != nil }, set: { if !$0 { a.error = nil } })) {
            Button("OK") {}
        } message: { Text(a.error ?? "") }
    }

    var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("PULSO").font(.system(size: 28, weight: .heavy)).tracking(4).foregroundStyle(Theme.grad)
                    Text("3D EQ").font(.caption.weight(.semibold)).tracking(3).foregroundStyle(.secondary)
                }
                Text("Ecualiza la música que suena en Pulso").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { a.s.on.toggle() } label: {
                Image(systemName: "power").font(.title3.bold()).foregroundStyle(a.s.on ? Color.white : Color.secondary)
                    .frame(width: 48, height: 48)
                    .background(a.s.on ? AnyShapeStyle(Theme.grad) : AnyShapeStyle(Color.white.opacity(0.06)), in: Circle())
                    .shadow(color: a.s.on ? Theme.violet.opacity(0.6) : .clear, radius: 12)
            }
            .accessibilityLabel(a.s.on ? "Apagar ecualizador" : "Encender ecualizador")
        }
        .padding(.top, 8)
    }

    var effects: some View {
        VStack(spacing: 14) {
            SectionTitle(text: "Efectos")
            HStack(spacing: 4) {
                Knob(name: "Bajos", value: a.s.bass, range: -12...12, step: 0.5, fmt: dB) { v in a.edit { $0.bass = v } }
                Knob(name: "Claridad", value: a.s.treble, range: -12...12, step: 0.5, fmt: dB) { v in a.edit { $0.treble = v } }
                Knob(name: "Ganancia", value: a.s.gain, range: -12...12, step: 0.5, fmt: dB) { v in a.s.gain = v }
            }
            Toggle(isOn: $a.s.antiClip) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Anti-saturación")
                    Text("Preamp aplicado: \(dB(a.preamp))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .tint(Theme.cyan)
        }
    }

    var reverbControls: some View {
        VStack(spacing: 10) {
            SectionTitle(text: "Reverb")
            HStack {
                Text("Ambiente")
                Spacer()
                Picker("Ambiente de reverb", selection: Binding(
                    get: { a.s.reverbStyle ?? .mediumHall },
                    set: { style in a.edit { $0.reverbStyle = style } }
                )) {
                    ForEach(ReverbStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(Theme.cyan)
            }
            HStack {
                Text("Intensidad")
                Spacer()
                Text("\(Int(a.s.space)) %").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { a.s.space },
                set: { value in a.edit { $0.space = value } }
            ), in: 0...100, step: 1)
            .tint(Theme.cyan)
            .accessibilityLabel("Intensidad de reverb")
            .accessibilityValue("\(Int(a.s.space)) por ciento")
        }
    }
}

/// La curva: arrastra cualquier punto hacia arriba o abajo.
struct CurveView: View {
    @EnvironmentObject var a: Audio
    @State private var drag: Int?
    private let range = 15.0

    var body: some View {
        GeometryReader { g in
            let W = g.size.width, H = g.size.height
            Canvas { ctx, _ in
                func x(_ f: Double) -> CGFloat { CGFloat(log10(f / 20) / 3) * W }
                func y(_ d: Double) -> CGFloat { H / 2 - CGFloat(d / range) * (H / 2 - 12) }
                for f in [20.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
                    var p = Path(); p.move(to: CGPoint(x: x(f), y: 0)); p.addLine(to: CGPoint(x: x(f), y: H))
                    ctx.stroke(p, with: .color(.white.opacity(0.06)))
                }
                for d in [-12.0, -6, 0, 6, 12] {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: y(d))); p.addLine(to: CGPoint(x: W, y: y(d)))
                    ctx.stroke(p, with: .color(.white.opacity(d == 0 ? 0.18 : 0.06)))
                    ctx.draw(Text((d > 0 ? "+" : "") + "\(Int(d))").font(.system(size: 9)).foregroundColor(.gray),
                             at: CGPoint(x: 3, y: y(d) - 2), anchor: .bottomLeading)
                }
                let r = EQMath.response(a.s)
                var curve = Path()
                for i in 0...120 {
                    let t = Double(i) / 120
                    let pt = CGPoint(x: CGFloat(t) * W, y: y(r(20 * pow(1000, t))))
                    if i == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
                }
                var fill = curve
                fill.addLine(to: CGPoint(x: W, y: y(0))); fill.addLine(to: CGPoint(x: 0, y: y(0))); fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(Gradient(colors: [Theme.violet.opacity(0.35), Theme.cyan.opacity(0.05), Theme.pink.opacity(0.25)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: H)))
                ctx.drawLayer { l in
                    l.addFilter(.shadow(color: Theme.cyan.opacity(0.8), radius: 6))
                    l.stroke(curve, with: .linearGradient(Gradient(colors: [Theme.violet, Theme.cyan, Theme.pink]),
                                                          startPoint: .zero, endPoint: CGPoint(x: W, y: 0)), lineWidth: 3)
                }
                for (i, f) in EQMath.freqs.enumerated() {
                    let c = CGPoint(x: x(Double(f)), y: y(r(Double(f))))
                    let dot = Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
                    ctx.fill(dot, with: .color(.white))
                    ctx.stroke(dot, with: .color(i == drag ? Theme.cyan : Theme.violet), lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if drag == nil {
                        let gap = { (i: Int) -> CGFloat in abs(CGFloat(log10(Double(EQMath.freqs[i]) / 20) / 3) * W - v.startLocation.x) }
                        drag = EQMath.freqs.indices.min { gap($0) < gap($1) }
                    }
                    guard let i = drag else { return }
                    let d = Double(H / 2 - v.location.y) / Double(H / 2 - 12) * range
                    a.edit { $0.bands[i] = Float((min(12, max(-12, d)) * 2).rounded() / 2) }
                }
                .onEnded { _ in drag = nil })
        }
        .frame(height: 190)
        .accessibilityHidden(true) // los faders de abajo hacen lo mismo y sí son accesibles
    }
}

struct Fader: View {
    let value: Float
    let label: String
    let onChange: (Float) -> Void

    private func set(_ v: Float) { onChange((min(12, max(-12, v)) * 2).rounded() / 2) }

    var body: some View {
        VStack(spacing: 6) {
            Text(value == 0 ? "0" : String(format: "%+g", value)).font(.caption2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader { g in
                let h = g.size.height
                ZStack(alignment: .top) {
                    Capsule().fill(Color.white.opacity(0.08)).frame(width: 5)
                    Circle().fill(.white).frame(width: 20, height: 20)
                        .shadow(color: Theme.cyan.opacity(0.9), radius: 6)
                        .offset(y: CGFloat(1 - (value + 12) / 24) * h - 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in set(12 - Float(v.location.y / h) * 24) })
            }
            .frame(height: 130)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Banda \(label) hercios")
        .accessibilityValue(dB(value))
        .accessibilityAdjustableAction { d in set(value + (d == .increment ? 1 : -1)) }
    }
}

struct Knob: View {
    let name: String
    let value: Float
    let range: ClosedRange<Float>
    let step: Float
    let fmt: (Float) -> String
    let onChange: (Float) -> Void
    @State private var start: Float?

    private func set(_ v: Float) { onChange((min(range.upperBound, max(range.lowerBound, v)) / step).rounded() * step) }

    var body: some View {
        let span = range.upperBound - range.lowerBound
        let t = Double((value - range.lowerBound) / span)
        VStack(spacing: 4) {
            ZStack {
                Circle().trim(from: 0, to: 0.75).stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().trim(from: 0, to: 0.75 * t).stroke(Theme.grad, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(135)).shadow(color: Theme.cyan.opacity(0.5), radius: 5)
                Circle().fill(Color.white.opacity(0.05)).padding(13)
                Capsule().fill(.white).frame(width: 3, height: 13).offset(y: -15).rotationEffect(.degrees(-135 + 270 * t))
            }
            .frame(width: 70, height: 70)
            Text(fmt(value)).font(.footnote.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(name.uppercased()).font(.system(size: 9, weight: .medium)).tracking(1).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if start == nil { start = value }
                set((start ?? value) - Float(v.translation.height) / 150 * span)
            }
            .onEnded { _ in start = nil })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(fmt(value))
        .accessibilityAdjustableAction { d in set(value + (d == .increment ? 2 : -2) * step) }
    }
}

struct PresetBar: View {
    @EnvironmentObject var a: Audio
    @State private var saving = false
    @State private var name = ""

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(builtInPresets.indices, id: \.self) { i in
                    chip(builtInPresets[i].name) { a.usePreset(builtInPresets[i].name, builtInPresets[i].p) }
                }
                ForEach(a.s.custom.keys.sorted(), id: \.self) { n in
                    chip(n) { if let p = a.s.custom[n] { a.usePreset(n, p) } }
                        .contextMenu { Button("Borrar", systemImage: "trash", role: .destructive) { a.deleteCustom(n) } }
                }
                Button { name = ""; saving = true } label: {
                    Label("Guardar", systemImage: "plus").font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .overlay(Capsule().stroke(Theme.cyan.opacity(0.5)))
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
        .alert("Guardar preset", isPresented: $saving) {
            TextField("Nombre", text: $name)
            Button("Guardar") { a.saveCustom(name) }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Mantén presionado un preset tuyo para borrarlo.") }
    }

    func chip(_ n: String, action: @escaping () -> Void) -> some View {
        let on = a.s.preset == n
        return Button(action: action) {
            Text(n).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(on ? AnyShapeStyle(Theme.grad) : AnyShapeStyle(Color.white.opacity(0.05)), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(on ? 0 : 0.1)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct PlayerBar: View {
    @EnvironmentObject var a: Audio
    @Binding var showLibrary: Bool
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.currentURL.map(Audio.title) ?? "Elige una canción").font(.subheadline.bold()).lineLimit(1)
                    Text("\(mmss(scrub ?? a.position)) / \(mmss(a.duration))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { a.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("Anterior")
                Button { a.toggle() } label: { Image(systemName: a.playing ? "pause.fill" : "play.fill").font(.title2) }
                    .accessibilityLabel(a.playing ? "Pausa" : "Reproducir")
                Button { a.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("Siguiente")
                Button { showLibrary = true } label: { Image(systemName: "music.note.list") }.accessibilityLabel("Tu música")
            }
            .font(.title3)
            .buttonStyle(.plain)
            Slider(value: Binding(get: { scrub ?? a.position }, set: { scrub = $0 }), in: 0...max(1, a.duration), onEditingChanged: { editing in
                if !editing, let t = scrub { a.seek(t); scrub = nil }
            })
            .tint(Theme.cyan)
            .disabled(a.currentURL == nil)
            .accessibilityLabel("Posición")
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}

struct LibraryView: View {
    @EnvironmentObject var a: Audio
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Group {
                if a.tracks.isEmpty {
                    ContentUnavailableView {
                        Label("Sin canciones", systemImage: "music.note")
                    } description: {
                        Text("Importa mp3, m4a, wav o flac desde Archivos. También puedes copiarlas a Archivos › En mi iPhone › Pulso.")
                    } actions: {
                        Button("Importar canciones") { importing = true }.buttonStyle(.borderedProminent).tint(Theme.violet)
                    }
                } else {
                    List {
                        ForEach(a.tracks, id: \.self) { u in
                            Button { a.play(u); dismiss() } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: u == a.currentURL ? "waveform" : "music.note").foregroundStyle(Theme.cyan).frame(width: 24)
                                    Text(Audio.title(u)).lineLimit(1)
                                }
                            }
                        }
                        .onDelete { idx in idx.map { a.tracks[$0] }.forEach(a.delete) }
                    }
                }
            }
            .navigationTitle("Tu música")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Listo") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { importing = true } label: { Image(systemName: "plus") }.accessibilityLabel("Importar canciones")
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { a.importFiles(urls) }
            }
        }
        .preferredColorScheme(.dark)
    }
}
