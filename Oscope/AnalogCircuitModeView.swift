import SwiftUI

struct AnalogCircuitModeView: View {
    @ObservedObject var audio: AudioEngineManager
    
    // Potentiometer positions (0.0 to 1.0)
    // 0.0 (-135deg, Left) -> 100kΩ
    // 1.0 (+135deg, Right) -> 1kΩ
    // Low Pass default: 1kΩ (pos 1.0) -> High cut-off (Passes more)
    @State private var knob1Pos: Double = 1.0
    @State private var knob2Pos: Double = 1.0
    // High Pass default: 100kΩ (pos 0.0) -> Low cut-off (Passes more)
    @State private var knob3Pos: Double = 0.0
    @State private var knob4Pos: Double = 0.0
    
    @State private var knob1Enabled: Bool = false
    @State private var knob2Enabled: Bool = true
    @State private var knob3Enabled: Bool = true
    @State private var knob4Enabled: Bool = false
    
    // Constants
    private let C1: Double = 1e-9   // 1nF
    private let C2: Double = 470e-12 // 470pF
    private let C3: Double = 33e-9  // 33nF
    private let C4: Double = 4.7e-9 // 4.7nF
    
    private let maxR: Double = 100_000 // 100kΩ
    private let minR: Double = 1000    // 1kΩ (Avoid div by zero)
    
    // Combined Frequencies
    @State private var equivalentLPHz: Double = 0.0
    @State private var equivalentHPHz: Double = 0.0
    
    var body: some View {
        VStack(spacing: 20) {
            Text("模拟电路模式 (RC 滤波器)")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        // LP 1nF (Knob 1)
                        VStack {
                            KnobView(value: $knob1Pos, isEnabled: $knob1Enabled)
                                .frame(height: 70)
                            Text("1nF")
                                .font(.caption2)
                            if knob1Enabled {
                                SmoothedValueText(calculateHz(knob1Pos, C1)) { value in
                                    formatHz(value)
                                }
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("OFF")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        
                        // LP 470pF (Knob 2)
                        VStack {
                            KnobView(value: $knob2Pos, isEnabled: $knob2Enabled)
                                .frame(height: 70)
                            Text("470pF")
                                .font(.caption2)
                            if knob2Enabled {
                                SmoothedValueText(calculateHz(knob2Pos, C2)) { value in
                                    formatHz(value)
                                }
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("OFF")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                
                // Spacer separating groups
                Spacer()
                    .frame(width: 30) // Explicit separation
                
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        // HP 33nF (Knob 3)
                        VStack {
                            KnobView(value: $knob3Pos, isEnabled: $knob3Enabled)
                                .frame(height: 70)
                            Text("33nF")
                                .font(.caption2)
                            if knob3Enabled {
                                SmoothedValueText(calculateHz(knob3Pos, C3)) { value in
                                    formatHz(value)
                                }
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("OFF")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        
                        // HP 4.7nF (Knob 4)
                        VStack {
                            KnobView(value: $knob4Pos, isEnabled: $knob4Enabled)
                                .frame(height: 70)
                            Text("4.7nF")
                                .font(.caption2)
                            if knob4Enabled {
                                SmoothedValueText(calculateHz(knob4Pos, C4)) { value in
                                    formatHz(value)
                                }
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("OFF")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

                Divider()
                    .padding(.vertical, 4)

                HStack(spacing: 24) {
                    HStack {
                        Toggle(isOn: $audio.lowPassInverseEnabled) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.uturn.backward")
                                    .foregroundStyle(.secondary)
                                    .imageScale(.small)
                                Text("低通反向")
                                    .font(.callout)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        Text("抵消外部低通")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    HStack {
                        Toggle(isOn: $audio.highPassInverseEnabled) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.uturn.forward")
                                    .foregroundStyle(.secondary)
                                    .imageScale(.small)
                                Text("高通反向")
                                    .font(.callout)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        Text("抵消外部高通")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 4)

        }
        .padding()
        .background(Color(UIColor.secondarySystemBackground))
        .cornerRadius(12)
        .onChange(of: knob1Pos) { _, _ in updateFilters() }
        .onChange(of: knob2Pos) { _, _ in updateFilters() }
        .onChange(of: knob3Pos) { _, _ in updateFilters() }
        .onChange(of: knob4Pos) { _, _ in updateFilters() }
        .onChange(of: knob1Enabled) { _, _ in updateFilters() }
        .onChange(of: knob2Enabled) { _, _ in updateFilters() }
        .onChange(of: knob3Enabled) { _, _ in updateFilters() }
        .onChange(of: knob4Enabled) { _, _ in updateFilters() }
        .onAppear {
            syncFromDigital()
            updateFilters()
        }
    }
    
    // Core Logic
    
    private func syncFromDigital() {
        // Frequency range checking helper
        func canSupport(hz: Double, c: Double) -> Bool {
            let minF = 1.0 / (2.0 * .pi * maxR * c)
            let maxF = 1.0 / (2.0 * .pi * minR * c)
            // Allow small tolerance (10%)
            return hz >= (minF * 0.9) && hz <= (maxF * 1.1)
        }
        
        // --- Low Pass Sync ---
        let lpEnabled = audio.lowPassEnabled
        let lpOrder = audio.lowPassOrder
        knob1Enabled = lpOrder >= 2
        knob2Enabled = true
        
        if !lpEnabled {
            knob1Enabled = false
            knob2Enabled = false
        } else {
            // Get available frequencies
            // Note: LP order >= 2, we use two stages if available.
            // If order == 1, we only have f1.
            let f1 = audio.lowPassCutoffHz
            // User instruction: LP multi-order uses same frequency for all stages
            let f2_raw = f1
            
            if lpOrder >= 2 {
                // We have two slots (Knob 1 and Knob 2) and two frequencies (f1, f2).
                // Try combinations to find best fit.
                let f2 = f2_raw // The second frequency
                
                // Option A: f1 -> K1, f2 -> K2
                let scoreA = (canSupport(hz: f1, c: C1) ? 1 : 0) + (canSupport(hz: f2, c: C2) ? 1 : 0)
                
                // Option B: f1 -> K2, f2 -> K1
                let scoreB = (canSupport(hz: f1, c: C2) ? 1 : 0) + (canSupport(hz: f2, c: C1) ? 1 : 0)
                
                knob1Enabled = true
                knob2Enabled = true
                
                if scoreB > scoreA {
                    // Swap assignment
                    knob1Pos = calculatePos(frequency: f2, capacitance: C1)
                    knob2Pos = calculatePos(frequency: f1, capacitance: C2)
                } else {
                    // Default assignment
                    knob1Pos = calculatePos(frequency: f1, capacitance: C1)
                    knob2Pos = calculatePos(frequency: f2, capacitance: C2)
                }
            } else {
                // 1st order: Try to find best fit among K1 and K2, but prefer K2 if both fit (user pref).
                // Previously prioritized K2.
                let fitK1 = canSupport(hz: f1, c: C1)
                let fitK2 = canSupport(hz: f1, c: C2)
                
                if fitK1 && !fitK2 {
                    // Only K1 supports it
                    knob1Enabled = true
                    knob2Enabled = false
                    knob1Pos = calculatePos(frequency: f1, capacitance: C1)
                } else {
                    // Default to K2 (or if K2 supports it)
                    knob1Enabled = false
                    knob2Enabled = true
                    knob2Pos = calculatePos(frequency: f1, capacitance: C2)
                }
            }
        }
        
        // --- High Pass Sync ---
        let hpEnabled = audio.highPassEnabled
        let hpOrder = audio.highPassOrder
        
        knob3Enabled = true
        knob4Enabled = hpOrder >= 2
        
        if !hpEnabled {
            knob3Enabled = false
            knob4Enabled = false
        } else {
            let f1 = audio.highPassCutoffHz
            let f2_raw = (audio.highPassExtraCutoffs.count > 0) ? audio.highPassExtraCutoffs[0] : f1
            
            if hpOrder >= 2 {
                let f2 = f2_raw
                
                // Option A: f1 -> K3(47nF), f2 -> K4(3.3nF)
                let scoreA = (canSupport(hz: f1, c: C3) ? 1 : 0) + (canSupport(hz: f2, c: C4) ? 1 : 0)
                
                // Option B: f1 -> K4(3.3nF), f2 -> K3(47nF)
                let scoreB = (canSupport(hz: f1, c: C4) ? 1 : 0) + (canSupport(hz: f2, c: C3) ? 1 : 0)
                
                knob3Enabled = true
                knob4Enabled = true
                
                if scoreB > scoreA {
                    // Swap: f1 on K4, f2 on K3
                    knob3Pos = calculatePos(frequency: f2, capacitance: C3)
                    knob4Pos = calculatePos(frequency: f1, capacitance: C4)
                } else {
                    // Default: f1 on K3, f2 on K4
                    knob3Pos = calculatePos(frequency: f1, capacitance: C3)
                    knob4Pos = calculatePos(frequency: f2, capacitance: C4)
                }
            } else {
                // 1st order: Prefer K3 (47nF)
                let fitK3 = canSupport(hz: f1, c: C3)
                let fitK4 = canSupport(hz: f1, c: C4)
                
                if fitK4 && !fitK3 {
                    knob3Enabled = false
                    knob4Enabled = true
                    knob4Pos = calculatePos(frequency: f1, capacitance: C4)
                } else {
                    knob3Enabled = true
                    knob4Enabled = false
                    knob3Pos = calculatePos(frequency: f1, capacitance: C3)
                }
            }
        }
    }
    
    private func calculatePos(frequency: Double, capacitance: Double) -> Double {
        if frequency <= 0 { return 0.0 }
        // f = 1/(2*pi*R*C) => R = 1/(2*pi*f*C)
        let r = 1.0 / (2.0 * .pi * frequency * capacitance)
        // pos = (maxR - R) / (maxR - minR)
        let pos = (maxR - r) / (maxR - minR)
        return min(max(pos, 0.0), 1.0)
    }

    private func R(from pos: Double) -> Double {
        // 0.0 -> maxR, 1.0 -> minR
        return maxR - (maxR - minR) * pos
    }
    
    private func calculateHz(_ pos: Double, _ C: Double) -> Double {
        let r = R(from: pos)
        return 1.0 / (2.0 * .pi * r * C)
    }
    
    private func formatHz(_ hz: Double) -> String {
        if hz <= 0 { return "OFF" }
        if hz >= 1000 {
            return String(format: "%.1f k", hz / 1000)
        } else {
            return String(format: "%.0f", hz)
        }
    }
    
    /// Solves for the -3dB point of two cascaded 1st order RC filters
    /// LP: (1 + x/f1^2)(1 + x/f2^2) = 2, where x = f^2
    /// HP: similar logic but inverted relations, or can solve for normalized
    private func equivalentCutoff(f1: Double?, f2: Double?, isHighPass: Bool) -> Double {
        // Handle cases where one or both are disabled
        if f1 == nil && f2 == nil { return 0 }
        if let v1 = f1, f2 == nil { return v1 }
        if f1 == nil, let v2 = f2 { return v2 }
        
        let fa = f1!
        let fb = f2!
        
        // Let x = f^2
        // LP: (1 + x/fa^2)(1 + x/fb^2) = 2
        // x^2 + x(fa^2 + fb^2) - fa^2*fb^2 = 0
        // Quadratic eq: a=1, b=(fa^2 + fb^2), c= -fa^2*fb^2
        // x = (-b + sqrt(b^2 - 4ac)) / 2a  (taking positive root for frequency)
        
        if !isHighPass {
            // Low Pass
            let a: Double = 1.0
            let b = (fa * fa) + (fb * fb)
            let c = -(fa * fa * (fb * fb))
            
            let x = (-b + sqrt(b * b - 4 * a * c)) / (2 * a)
            return sqrt(x)
        } else {
            // High Pass
            // |H|^2 = [ (f/fa)^2 / (1 + (f/fa)^2) ] * [ (f/fb)^2 / (1 + (f/fb)^2) ] = 0.5
            // Let u = 1/f^2. Then term is (1/u / fa^2) / (1 + 1/(u*fa^2)) = 1 / (u*fa^2 + 1) ? No.
            // Term = 1 / (1 + (fa/f)^2).
            // (1 + (fa/f)^2) * (1 + (fb/f)^2) = 2
            // Let y = 1/f^2. (1 + y*fa^2)(1 + y*fb^2) = 2
            // Same form as LP but with variable y = 1/f^2 and constants A=fa^2, B=fb^2.
            // y^2 + y(1/fa^2 + 1/fb^2) ... no wait.
            // Expansion: 1 + y*fb^2 + y*fa^2 + y^2*fa^2*fb^2 = 2
            // y^2(fa^2*fb^2) + y(fa^2 + fb^2) - 1 = 0
            // Solve for y.
            // f = 1/sqrt(y)
            
            let A = (fa * fa) * (fb * fb)
            let B = (fa * fa) + (fb * fb)
            let C = -1.0
            
            let y = (-B + sqrt(B * B - 4 * A * C)) / (2 * A)
            return 1.0 / sqrt(y)
        }
    }
    
    private func updateFilters() {
        // Calculate raw cutoffs
        let lp1 = knob1Enabled ? calculateHz(knob1Pos, C1) : nil
        let lp2 = knob2Enabled ? calculateHz(knob2Pos, C2) : nil
        let hp1 = knob3Enabled ? calculateHz(knob3Pos, C3) : nil
        let hp2 = knob4Enabled ? calculateHz(knob4Pos, C4) : nil
        
        // Update Displays
        equivalentLPHz = equivalentCutoff(f1: lp1, f2: lp2, isHighPass: false)
        equivalentHPHz = equivalentCutoff(f1: hp1, f2: hp2, isHighPass: true)
        
        // Update Audio Engine
        
        // Low Pass Logic
        var lpCutoffs: [Double] = []
        if let v = lp1 { lpCutoffs.append(v) }
        if let v = lp2 { lpCutoffs.append(v) }
        
        if lpCutoffs.isEmpty {
            audio.lowPassEnabled = true
            audio.lowPassOrder = 1
            audio.lowPassCutoffHz = 30_000
            if audio.lowPassExtraCutoffs.count > 0 {
                audio.lowPassExtraCutoffs[0] = 30_000
            }
        } else {
            audio.lowPassEnabled = true
            audio.lowPassOrder = lpCutoffs.count
            
            // For LP, the lower frequency is dominant. Sort Ascending.
            // Also user requested LP multi-order behaves as if same frequency.
            // But if analog knobs are distinct, we pass distinct values to engine?
            // "低通多阶滤波是和第一阶相同的截止频率的" -> This was for Digital->Analog sync.
            // For Analog->Digital, we map dominant to main.
            let sortedLP = lpCutoffs.sorted(by: <)
            
            // First stage (Dominant)
            audio.lowPassCutoffHz = sortedLP[0]
            // Extra stages
            if sortedLP.count > 1 {
                if audio.lowPassExtraCutoffs.count > 0 {
                    audio.lowPassExtraCutoffs[0] = sortedLP[1]
                }
            }
        }
        
        // High Pass Logic
        var hpCutoffs: [Double] = []
        if let v = hp1 { hpCutoffs.append(v) }
        if let v = hp2 { hpCutoffs.append(v) }
        
        if hpCutoffs.isEmpty {
            audio.highPassEnabled = true
            audio.highPassOrder = 1
            audio.highPassCutoffHz = 30
            if audio.highPassExtraCutoffs.count > 0 {
                audio.highPassExtraCutoffs[0] = 30
            }
        } else {
            audio.highPassEnabled = true
            audio.highPassOrder = hpCutoffs.count
            
            // For HP, the higher frequency is dominant. Sort Descending.
            // This ensures Main Digital Slider controls the effective cutoff.
            let sortedHP = hpCutoffs.sorted(by: >)
            
            // First stage (Dominant/Main)
            audio.highPassCutoffHz = sortedHP[0]
            // Extra stages
            if sortedHP.count > 1 {
                if audio.highPassExtraCutoffs.count > 0 {
                    audio.highPassExtraCutoffs[0] = sortedHP[1]
                }
            }
        }
    }
}
