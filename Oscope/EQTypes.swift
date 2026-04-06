import Foundation

// MARK: - Minimal EQ model/types to satisfy recovered UI

enum EQBandType: String, CaseIterable, Identifiable {
    case lowShelf = "Low Shelf"
    case peaking = "Peaking"
    case highShelf = "High Shelf"

    var id: String { rawValue }
}

struct EQBand: Identifiable, Equatable {
    let id = UUID()

    var enabled: Bool = true
    var type: EQBandType
    var frequencyHz: Double
    var q: Double
    var gainDb: Double
}

// MARK: - Slider/quantization helpers referenced by OscopeMainView

func oscopeEQ_DefaultFrequencyHz(forBand index: Int) -> Double {
    switch index {
    case 0: return 50
    case 1: return 300
    case 2: return 1500
    default: return 6000
    }
}

func oscopeEQ_QuantizeFrequencyHz(_ hz: Double) -> Double {
    // Simple rule: integer Hz, clamped 20..20k.
    let clamped = min(max(hz, 20.0), 20_000.0)
    return clamped.rounded()
}

func oscopeEQ_GainDbFromSlider(_ v: Double) -> Double {
    // Symmetric non-linear mapping with 0 dB at the middle (0.5).
    // We want:
    // - v = 0.5 -> 0 dB
    // - v = 0.0 -> -32 dB
    // - v = 1.0 -> +32 dB
    // And more resolution near 0 dB.
    let x = min(max(v, 0.0), 1.0)
    let t = 2.0 * x - 1.0          // [-1, +1]
    let sign = (t >= 0) ? 1.0 : -1.0
    let a = abs(t)

    // "Parabolic" feel: y = a^gamma with gamma > 1 gives finer control near 0.
    let gamma = 2.2
    let shaped = pow(a, gamma)     // [0, 1]

    return sign * 32.0 * shaped
}

func oscopeEQ_GainSliderFromDb(_ db: Double) -> Double {
    // Inverse of oscopeEQ_GainDbFromSlider
    let clamped = min(max(db, -32.0), 32.0)
    let sign = (clamped >= 0) ? 1.0 : -1.0
    let a = abs(clamped) / 32.0

    let gamma = 2.2
    let inv = pow(a, 1.0 / gamma)

    let t = sign * inv   // [-1, 1]
    return min(max((t + 1.0) * 0.5, 0.0), 1.0)
}

func oscopeEQ_QValueFromSlider(_ v: Double) -> Double {
    // Log-ish mapping 0..1 -> 0.2..6
    let x = min(max(v, 0.0), 1.0)
    let minQ = 0.2
    let maxQ = 6.0
    let minLog = log(minQ)
    let maxLog = log(maxQ)
    return exp(minLog + (maxLog - minLog) * x)
}

func oscopeEQ_QSliderFromValue(_ q: Double) -> Double {
    let minQ = 0.2
    let maxQ = 6.0
    let qq = min(max(q, minQ), maxQ)
    let minLog = log(minQ)
    let maxLog = log(maxQ)
    return min(max((log(qq) - minLog) / (maxLog - minLog), 0.0), 1.0)
}
