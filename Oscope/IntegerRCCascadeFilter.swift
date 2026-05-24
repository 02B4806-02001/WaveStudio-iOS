import Foundation

/// Integer-order cascade of 1-pole RC sections.
///
/// This replaces the old fractional-order behavior with strict integer order:
/// - Order N = cascade N identical 1‑pole sections
/// - Order 0 = bypass
///
/// Implemented as cascaded first-order IIR sections realized as biquads.
struct IntegerRCCascadeFilter {
    enum Kind { case lowpass, highpass }

    var kind: Kind
    var sampleRate: Double
    var cutoffs: [Double]
    var order: Int
    /// When true, pre-warp each stage's cutoff so the overall cascade -3dB point matches the desired cutoff.
    var filterCompensation: Bool = true

    /// When true, computes the inverse filter response.
    /// - LP inverse: all‑zero FIR that undoes the low‑pass magnitude (boosts highs).
    /// - HP inverse: stable approximation with a leaky integrator (boosts lows).
    var inverse: Bool = false

    private var stages: [Biquad] = []
    
    // Parameter smoothing state
    private var smoothedCutoffs: [Double] = []
    // Smoothing factor (0.0 < alpha < 1.0). Lower = slower smoothing.
    // 0.2 provides a reasonable balance between responsiveness and smoothness for block-rate updates.
    private let smoothingAlpha: Double = 0.2

    init(kind: Kind, sampleRate: Double, cutoffs: [Double], order: Int) {
        self.kind = kind
        self.sampleRate = sampleRate
        self.cutoffs = cutoffs
        self.order = order
        self.smoothedCutoffs = cutoffs // Initialize smoothed values to target
        rebuild(resetState: true)
    }
    
    init(kind: Kind, sampleRate: Double, cutoff: Double, order: Int) {
        self.init(kind: kind, sampleRate: sampleRate, cutoffs: [cutoff], order: order)
    }

    mutating func rebuild(resetState: Bool) {
        _ = max(sampleRate, 8_000) // let sr = ...
        let n = max(order, 0)

        // Ensure stages array is correct size
        if stages.count != n {
            stages = []
            stages.reserveCapacity(n)
            for _ in 0..<n { stages.append(Biquad()) }
        }
        
        // Ensure smoothedCutoffs array is correct size
        // If growing, fill new slots with target value to avoid sweep
        if smoothedCutoffs.count < n {
            for i in smoothedCutoffs.count..<n {
                let target = (i < cutoffs.count) ? cutoffs[i] : (cutoffs.last ?? 1000.0)
                smoothedCutoffs.append(target)
            }
        } else if smoothedCutoffs.count > n {
            smoothedCutoffs = Array(smoothedCutoffs.prefix(n))
        }
        
        // Force update coefficients based on smoothedCutoffs (which might be updated or just initialized)
        // If resetState is true, we snap smoothed to target immediately
        if resetState {
            smoothedCutoffs = []
            for i in 0..<n {
                let target = (i < cutoffs.count) ? cutoffs[i] : (cutoffs.last ?? 1000.0)
                smoothedCutoffs.append(target)
            }
        }
        
        updateCoefficients()

        if resetState {
            for i in stages.indices { stages[i].reset() }
        }
    }
    
    private mutating func updateCoefficients() {
        let sr = max(sampleRate, 8_000)
        let n = stages.count
        
        // Pre-warp factor for cascaded 1-pole sections:
        // For N identical stages, overall -3dB frequency = fc_stage * sqrt(2^(1/N) - 1)
        // To achieve desired fc_total, each stage's cutoff must be scaled as:
        //   fc_stage = fc_total / sqrt(2^(1/N) - 1)
        let warpFactor: Double
        if filterCompensation, n > 1 {
            warpFactor = 1.0 / sqrt(pow(2.0, 1.0 / Double(n)) - 1.0)
        } else {
            warpFactor = 1.0
        }
        
        for i in stages.indices {
            // Use smoothed cutoff for this stage
            let fc = (i < smoothedCutoffs.count) ? smoothedCutoffs[i] : 1000.0
            
            // Apply pre-warping so the cascade's combined -3dB point matches the target
            let fcWarped = fc * warpFactor
            
            let safeFc = min(max(fcWarped, 1.0), sr * 0.49)
            let x = exp(-2.0 * Double.pi * safeFc / sr)
            
            if inverse {
                if kind == .lowpass {
                    // LP inverse: H_inv(z) = (1 - α·z⁻¹) / (1 - α)
                    // All-zero (FIR) — undoes the forward low‑pass pole.
                    let invScale = Float(1.0 / (1.0 - x))
                    stages[i].b0 = invScale
                    stages[i].b1 = Float(-x) * invScale
                    stages[i].b2 = 0
                    stages[i].a1 = 0
                    stages[i].a2 = 0
                } else {
                    // HP inverse: 2/(1+α) · (1 - α·z⁻¹) / (1 - δ·z⁻¹)
                    // Forward HP has zero at z=1 (DC).  The inverse would have an
                    // unstable pole at z=1, so we use a leaky integrator (δ ≈ 1).
                    let delta = min(x + 0.5 * (1.0 - x), 0.99999)
                    let hpScale = Float(2.0 / (1.0 + x))
                    stages[i].b0 = hpScale
                    stages[i].b1 = Float(-x) * hpScale
                    stages[i].b2 = 0
                    stages[i].a1 = Float(-delta)
                    stages[i].a2 = 0
                }
                continue
            }
            
            if kind == .lowpass {
                stages[i].b0 = Float(1.0 - x)
                stages[i].b1 = 0
                stages[i].b2 = 0
                stages[i].a1 = Float(-x)
                stages[i].a2 = 0
            } else {
                let b0 = (1.0 + x) * 0.5
                stages[i].b0 = Float(b0)
                stages[i].b1 = Float(-b0)
                stages[i].b2 = 0
                stages[i].a1 = Float(-x)
                stages[i].a2 = 0
            }
        }
    }

    mutating func reset() {
        for i in stages.indices { stages[i].reset() }
        // Snap smoothed values to targets on reset
        for i in 0..<min(cutoffs.count, smoothedCutoffs.count) {
            smoothedCutoffs[i] = cutoffs[i]
        }
        updateCoefficients()
    }

    mutating func process(_ samples: inout [Float]) {
        guard order > 0, !samples.isEmpty else { return }
        
        // 1. Smooth parameters towards target
        var needsUpdate = false
        // Ensure smoothedCutoffs matches stage count (in case order changed without full rebuild logic flow)
        if smoothedCutoffs.count != stages.count {
             // Fallback: just resize roughly. rebuild() largely handles this but safety first.
             rebuild(resetState: false) 
        }
        
        for i in stages.indices {
            let target = (i < cutoffs.count) ? cutoffs[i] : (cutoffs.last ?? 1000.0)
            let current = smoothedCutoffs[i]
            
            if abs(current - target) > 0.01 {
                // Apply smoothing: current = current + alpha * (target - current)
                let next = current + smoothingAlpha * (target - current)
                smoothedCutoffs[i] = next
                needsUpdate = true
            }
        }
        
        // 2. If smoothed values changed, update coefficients for this block
        if needsUpdate {
            updateCoefficients()
        }
        
        // 3. Process audio
        for i in stages.indices {
            stages[i].process(&samples)
        }
    }
}
