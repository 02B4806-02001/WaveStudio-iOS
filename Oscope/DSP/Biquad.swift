import Foundation

/// Direct Form I biquad.
struct Biquad {
    // Normalized so that a0 = 1.
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0

    // State
    private var x1: Float = 0
    private var x2: Float = 0
    private var y1: Float = 0
    private var y2: Float = 0

    mutating func reset() {
        x1 = 0; x2 = 0; y1 = 0; y2 = 0
    }

    mutating func process(_ x: inout [Float]) {
        if x.isEmpty { return }
        for i in 0..<x.count {
            let x0 = x[i]
            let y0 = b0 * x0 + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1
            x1 = x0
            y2 = y1
            y1 = y0
            x[i] = y0
        }
    }
}

enum BiquadDesign {
        static func lowShelf(sampleRate: Double, cutoffHz: Double, q: Double = 1.0, gainDb: Double) -> Biquad {
            let sr = max(8_000.0, sampleRate)
            let fc = min(max(1.0, cutoffHz), sr * 0.49)
            let A = pow(10.0, gainDb / 40.0)
            let w0 = 2.0 * Double.pi * (fc / sr)
            let cosw0 = cos(w0)
            let sinw0 = sin(w0)
            let alpha = sinw0 / (2.0 * max(0.001, q))
            let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

            let b0 =    A * ((A + 1.0) - (A - 1.0) * cosw0 + twoSqrtAAlpha)
            let b1 =  2.0 * A * ((A - 1.0) - (A + 1.0) * cosw0)
            let b2 =    A * ((A + 1.0) - (A - 1.0) * cosw0 - twoSqrtAAlpha)
            let a0 =         (A + 1.0) + (A - 1.0) * cosw0 + twoSqrtAAlpha
            let a1 =   -2.0 * ((A - 1.0) + (A + 1.0) * cosw0)
            let a2 =         (A + 1.0) + (A - 1.0) * cosw0 - twoSqrtAAlpha

            return normalized(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
        }

    static func lowPass(sampleRate: Double, cutoffHz: Double, q: Double = 0.70710678118) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let fc = min(max(1.0, cutoffHz), sr * 0.49)
        let w0 = 2.0 * Double.pi * (fc / sr)
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 / (2.0 * max(0.001, q))

        let b0 = (1.0 - cosw0) / 2.0
        let b1 = 1.0 - cosw0
        let b2 = (1.0 - cosw0) / 2.0
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosw0
        let a2 = 1.0 - alpha

        return normalized(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    static func highPass(sampleRate: Double, cutoffHz: Double, q: Double = 0.70710678118) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let fc = min(max(1.0, cutoffHz), sr * 0.49)
        let w0 = 2.0 * Double.pi * (fc / sr)
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 / (2.0 * max(0.001, q))

        let b0 = (1.0 + cosw0) / 2.0
        let b1 = -(1.0 + cosw0)
        let b2 = (1.0 + cosw0) / 2.0
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosw0
        let a2 = 1.0 - alpha

        return normalized(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    static func highShelf(sampleRate: Double, cutoffHz: Double, q: Double = 1.0, gainDb: Double) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let fc = min(max(1.0, cutoffHz), sr * 0.49)
        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * (fc / sr)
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

        return normalized(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    /// Inverse of a 1st-order RC high-pass filter.
    /// Compensates for analog HPF roll-off below `cutoffHz`.
    /// Uses the same pole/zero relationship as IntegerRCCascadeFilter.
    static func rcHighPassCompensation(sampleRate: Double, cutoffHz: Double) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let fc = min(max(1.0, cutoffHz), sr * 0.49)
        let x = exp(-2.0 * Double.pi * fc / sr)
        let scale = 2.0 / (1.0 + x)
        var bq = Biquad()
        bq.b0 = Float(scale)
        bq.b1 = Float(-scale * x)
        bq.b2 = 0
        bq.a1 = -1.0   // denominator 1 - z⁻¹, pole at z=1 (DC)
        bq.a2 = 0
        return bq
    }

    /// Inverse of a 1st-order RC low-pass filter.
    /// Compensates for analog LPF roll-off above `cutoffHz`.
    /// Uses the same pole/zero relationship as IntegerRCCascadeFilter.
    static func rcLowPassCompensation(sampleRate: Double, cutoffHz: Double) -> Biquad {
        let sr = max(8_000.0, sampleRate)
        let fc = min(max(1.0, cutoffHz), sr * 0.49)
        let x = exp(-2.0 * Double.pi * fc / sr)
        let invGain = 1.0 / (1.0 - x)
        var bq = Biquad()
        bq.b0 = Float(invGain)
        bq.b1 = Float(-invGain * x)
        bq.b2 = 0
        bq.a1 = 0
        bq.a2 = 0
        return bq
    }

    private static func normalized(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) -> Biquad {
        let invA0 = 1.0 / a0
        var biquad = Biquad()
        biquad.b0 = Float(b0 * invA0)
        biquad.b1 = Float(b1 * invA0)
        biquad.b2 = Float(b2 * invA0)
        biquad.a1 = Float(a1 * invA0)
        biquad.a2 = Float(a2 * invA0)
        return biquad
    }
}
