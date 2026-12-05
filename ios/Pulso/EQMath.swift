import SwiftUI

enum ReverbStyle: String, Codable, CaseIterable {
    case smallRoom, mediumHall, largeHall, plate

    var title: String {
        switch self {
        case .smallRoom: return "Sala pequeña"
        case .mediumHall: return "Auditorio mediano"
        case .largeHall: return "Auditorio grande"
        case .plate: return "Placa"
        }
    }
}

struct Preset: Codable, Equatable {
    var bands: [Float]
    var bass: Float = 0
    var treble: Float = 0
    var space: Float = 0 // Intensidad de reverb (0...100).
    var reverbStyle: ReverbStyle? // Los presets anteriores usan el auditorio mediano.
}

struct Settings: Codable, Equatable {
    var on = true
    var bands: [Float] = Array(repeating: 0, count: 10)
    var bass: Float = 0
    var treble: Float = 0
    var space: Float = 0
    var reverbStyle: ReverbStyle?
    var gain: Float = 0
    var antiClip = true
    var preset = "Plano"
    var custom: [String: Preset] = [:]
}

let builtInPresets: [(name: String, p: Preset)] = [
    ("Plano", Preset(bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
    ("Bajos potentes", Preset(bands: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0], bass: 3)),
    ("Voces", Preset(bands: [-2, -1, 0, 2, 3, 3, 2, 1, 0, -1])),
    ("Rock", Preset(bands: [4, 3, 1, -1, -2, -1, 1, 3, 4, 4])),
    ("Electrónica", Preset(bands: [5, 4, 1, 0, -2, 0, 1, 2, 4, 5], bass: 2, treble: 1, space: 15)),
    ("Hip-hop", Preset(bands: [5, 4, 2, 1, -1, -1, 1, 0, 1, 2], bass: 2)),
    ("Cine", Preset(bands: [4, 3, 1, 0, -1, 1, 2, 3, 2, 1], bass: 2, space: 35)),
    ("Gaming", Preset(bands: [1, 1, 0, -1, 0, 2, 4, 5, 3, 1], treble: 1, space: 20)),
    ("Podcast", Preset(bands: [-4, -3, -1, 1, 3, 3, 2, 1, 0, -2])),
    ("Clásica", Preset(bands: [3, 2, 1, 0, 0, 0, -1, 0, 2, 3], treble: 1, space: 30)),
    ("Noche", Preset(bands: [-3, -2, -1, 0, 1, 1, 1, 0, -1, -2], bass: -2, treble: -1)),
]

/// Matemática del sonido: cuánto sube o baja cada filtro en cada frecuencia (biquad RBJ). Igual que en Pulso PC.
enum EQMath {
    static let freqs: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let names = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let rate = 48000.0

    static func biquad(_ type: String, _ f0: Double, _ g: Double, _ q: Double) -> (Double) -> Double {
        let A = pow(10, g / 40), w = 2 * Double.pi * f0 / rate, c = cos(w), al = sin(w) / (2 * q)
        let sq = 2 * A.squareRoot() * al, ap = A + 1, am = A - 1
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a0 = 0.0, a1 = 0.0, a2 = 0.0
        switch type {
        case "pk":
            b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * c; a2 = 1 - al / A
        case "ls":
            b0 = A * (ap - am * c + sq); b1 = 2 * A * (am - ap * c); b2 = A * (ap - am * c - sq)
            a0 = ap + am * c + sq; a1 = -2 * (am + ap * c); a2 = ap + am * c - sq
        default: // "hs"
            b0 = A * (ap + am * c + sq); b1 = -2 * A * (am + ap * c); b2 = A * (ap + am * c - sq)
            a0 = ap - am * c + sq; a1 = 2 * (am - ap * c); a2 = ap - am * c - sq
        }
        return { f in
            let p = 2 * Double.pi * f / rate
            let nr = b0 + b1 * cos(p) + b2 * cos(2 * p), ni = -(b1 * sin(p) + b2 * sin(2 * p))
            let dr = a0 + a1 * cos(p) + a2 * cos(2 * p), di = -(a1 * sin(p) + a2 * sin(2 * p))
            return 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
        }
    }

    static func response(_ s: Settings) -> (Double) -> Double {
        var fs: [(Double) -> Double] = []
        if s.bass != 0 { fs.append(biquad("ls", 105, Double(s.bass), 0.71)) }
        if s.treble != 0 { fs.append(biquad("hs", 6000, Double(s.treble), 0.71)) }
        for (i, g) in s.bands.enumerated() where g != 0 { fs.append(biquad("pk", Double(freqs[i]), Double(g), 1.41)) }
        return { f in fs.reduce(0) { $0 + $1(f) } }
    }

    /// Cuánto sube la curva en su punto más alto (para que Anti-saturación baje justo eso).
    static func peak(_ s: Settings) -> Float {
        let r = response(s)
        var m = 0.0
        for i in 0...300 { m = max(m, r(20 * pow(1000, Double(i) / 300))) }
        return Float(m)
    }
}

enum Theme {
    static let violet = Color(red: 0.49, green: 0.36, blue: 1)
    static let cyan = Color(red: 0, green: 0.88, blue: 1)
    static let pink = Color(red: 1, green: 0.31, blue: 0.85)
    static let bg = Color(red: 0.03, green: 0.03, blue: 0.06)
    static let grad = LinearGradient(colors: [violet, cyan, pink], startPoint: .leading, endPoint: .trailing)
}
