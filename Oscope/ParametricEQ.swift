import Foundation

/// Simple parametric EQ implemented as a cascade of biquads (RBJ cookbook).
///
/// Supports band types used by the UI:
/// - lowShelf
/// - peaking
/// - highShelf
///
/// Notes:
/// - Assumes mono processing (the app runs DSP in mono and duplicates to output channels).
/// - Designed for stability and simplicity rather than ultra-optimized performance.
struct ParametricEQ {
    var sampleRate: Double
    var bands: [EQBand]

    // Internal biquads and state. One per band.
    private var biquads: [Biquad] = []

    init(sampleRate: Double, bands: [EQBand]) {
        self.sampleRate = sampleRate
        self.bands = bands
        rebuild(resetState: true)
    }

    mutating func rebuild(resetState: Bool) {
        let sr = max(sampleRate, 8_000)
        biquads = bands.map { b in
            guard b.enabled else { return Biquad() }
            let f = min(max(b.frequencyHz, 20.0), sr * 0.49)
            let q = max(0.1, b.q)
            let gainDb = max(-40.0, min(40.0, b.gainDb))
            switch b.type {
            case .lowShelf:
                return BiquadDesignRBJ.lowShelf(sampleRate: sr, frequencyHz: f, q: q, gainDb: gainDb)
            case .peaking:
                return BiquadDesignRBJ.peaking(sampleRate: sr, frequencyHz: f, q: q, gainDb: gainDb)
            case .highShelf:
                return BiquadDesignRBJ.highShelf(sampleRate: sr, frequencyHz: f, q: q, gainDb: gainDb)
            }
        }

        if resetState {
            for i in biquads.indices { biquads[i].reset() }
        }
    }

    mutating func process(_ samples: inout [Float]) {
        guard !samples.isEmpty else { return }
        // If bands changed without calling rebuild (rare), keep things safe.
        if biquads.count != bands.count { rebuild(resetState: false) }

        for i in biquads.indices {
            if i < bands.count, bands[i].enabled {
                biquads[i].process(&samples)
            }
        }
    }

    /// Returns linear magnitude (not dB).
    func magnitudeResponse(frequenciesHz: [Double]) -> [Double] {
        let sr = max(sampleRate, 8_000)
        let effectiveBiquads: [Biquad] = {
            if biquads.count == bands.count, !biquads.isEmpty { return biquads }
            // If called before rebuild has run on this instance, synthesize coefficients on the fly.
            return bands.map { b in
                guard b.enabled else { return Biquad() }
                let f = min(max(b.frequencyHz, 20.0), sr * 0.49)
                let q = max(0.1, b.q)
                let gainDb = max(-40.0, min(40.0, b.gainDb))
                switch b.type {
                case .lowShelf:
                    return BiquadDesignRBJ.lowShelf(sampleRate: sr, frequencyHz: f, q: q, gainDb: gainDb)
                case .peaking:
                    return BiquadDesignRBJ.peaking(sampleRate: sr, frequencyHz: f, q: q, gainDb: gainDb)
                case .highShelf:
                    return BiquadDesignRBJ.highShelf(sampleRate: sr, frequencyHz: f, q: q, gainDb: gainDb)
                }
            }
        }()

        return frequenciesHz.map { f in
            let w = 2.0 * Double.pi * (min(max(f, 1.0), sr * 0.49) / sr)
            let z1 = ComplexUnitCircle(w)
            var mag = 1.0
            for b in effectiveBiquads {
                mag *= b.magnitude(at: z1)
            }
            return mag
        }
    }
}

// MARK: - RBJ biquad designs for EQ

private enum BiquadDesignRBJ {
    static func peaking(sampleRate: Double, frequencyHz: Double, q: Double, gainDb: Double) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let f0 = min(max(20.0, frequencyHz), sr * 0.49)

        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * (f0 / sr)
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 / (2.0 * max(0.001, q))

        let b0 = 1.0 + alpha * A
        let b1 = -2.0 * cosw0
        let b2 = 1.0 - alpha * A
        let a0 = 1.0 + alpha / A
        let a1 = -2.0 * cosw0
        let a2 = 1.0 - alpha / A

        return normalize(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    static func lowShelf(sampleRate: Double, frequencyHz: Double, q: Double, gainDb: Double) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let f0 = min(max(20.0, frequencyHz), sr * 0.49)

        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * (f0 / sr)
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        // RBJ shelf uses S, but we map Q -> S via alpha with sqrt(A).
        let alpha = sinw0 / (2.0 * max(0.001, q))
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

        let b0 =    A * ((A + 1.0) - (A - 1.0) * cosw0 + twoSqrtAAlpha)
        let b1 =  2.0 * A * ((A - 1.0) - (A + 1.0) * cosw0)
        let b2 =    A * ((A + 1.0) - (A - 1.0) * cosw0 - twoSqrtAAlpha)
        let a0 =         (A + 1.0) + (A - 1.0) * cosw0 + twoSqrtAAlpha
        let a1 =   -2.0 * ((A - 1.0) + (A + 1.0) * cosw0)
        let a2 =         (A + 1.0) + (A - 1.0) * cosw0 - twoSqrtAAlpha

        return normalize(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    static func highShelf(sampleRate: Double, frequencyHz: Double, q: Double, gainDb: Double) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let f0 = min(max(20.0, frequencyHz), sr * 0.49)

        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * (f0 / sr)
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 / (2.0 * max(0.001, q))
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

        let b0 =    A * ((A + 1.0) + (A - 1.0) * cosw0 + twoSqrtAAlpha)
        let b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw0)
        let b2 =    A * ((A + 1.0) + (A - 1.0) * cosw0 - twoSqrtAAlpha)
        let a0 =         (A + 1.0) - (A - 1.0) * cosw0 + twoSqrtAAlpha
        let a1 =    2.0 * ((A - 1.0) - (A + 1.0) * cosw0)
        let a2 =         (A + 1.0) - (A - 1.0) * cosw0 - twoSqrtAAlpha

        return normalize(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    private static func normalize(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) -> Biquad {
        let invA0 = 1.0 / a0
        var b = Biquad()
        b.b0 = Float(b0 * invA0)
        b.b1 = Float(b1 * invA0)
        b.b2 = Float(b2 * invA0)
        b.a1 = Float(a1 * invA0)
        b.a2 = Float(a2 * invA0)
        return b
    }
}

// MARK: - Minimal complex helper for H(e^jw)

/// Represents e^{-jw} and e^{-j2w} efficiently.
private struct ComplexUnitCircle {
    let cosw: Double
    let sinw: Double

    init(_ w: Double) {
        cosw = cos(w)
        sinw = sin(w)
    }

    // e^{-jw} = cos(w) - j sin(w)
    var z1Real: Double { cosw }
    var z1Imag: Double { -sinw }

    // e^{-j2w} computed via angle-doubling.
    var z2Real: Double { cosw * cosw - sinw * sinw }
    var z2Imag: Double { -2.0 * sinw * cosw }
}

private extension Biquad {
    /// Magnitude of the transfer function at z = e^{jw} on the unit circle.
    func magnitude(at z: ComplexUnitCircle) -> Double {
        // H(z) = (b0 + b1 z^{-1} + b2 z^{-2}) / (1 + a1 z^{-1} + a2 z^{-2})
        let b0 = Double(self.b0)
        let b1 = Double(self.b1)
        let b2 = Double(self.b2)
        let a1 = Double(self.a1)
        let a2 = Double(self.a2)

        let numReal = b0 + b1 * z.z1Real + b2 * z.z2Real
        let numImag = 0.0 + b1 * z.z1Imag + b2 * z.z2Imag
        let denReal = 1.0 + a1 * z.z1Real + a2 * z.z2Real
        let denImag = 0.0 + a1 * z.z1Imag + a2 * z.z2Imag

        let numMag2 = numReal * numReal + numImag * numImag
        let denMag2 = denReal * denReal + denImag * denImag
        if denMag2 <= 0 { return 0 }
        return sqrt(numMag2 / denMag2)
    }
}
