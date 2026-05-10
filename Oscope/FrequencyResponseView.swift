import SwiftUI

/// Frequency response plot (magnitude in dB vs frequency in Hz).
///
/// - `frequenciesHz`: log-spaced x samples (20..20k typically)
/// - `eqMagnitudes`: EQ-only linear magnitude (1.0 = 0 dB)
/// - `filterMagnitudes`: HP/LP-only linear magnitude
/// - `totalMagnitudes`: combined linear magnitude
struct FrequencyResponseView: View {
    let frequenciesHz: [Double]
    let eqMagnitudes: [Double]
    let filterMagnitudes: [Double]
    let totalMagnitudes: [Double]
    let showsFilterReferenceCurves: Bool
    let minDb: Double
    let maxDb: Double

    private func db(_ mag: Double) -> Double {
        let m = max(mag, 1e-9)
        return 20.0 * log10(m)
    }

    private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(x, lo), hi)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("频率响应曲线")
                .font(.headline)

            GeometryReader { _ in
                let inset: CGFloat = 6

                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(0.08))
                    .overlay {
                        Canvas { ctx, size in
                            let outerW = max(size.width, 1)
                            let outerH = max(size.height, 1)

                            let plotW = max(outerW - inset * 2, 1)
                            let plotH = max(outerH - inset * 2, 1)

                            let minF = max(1.0, frequenciesHz.first ?? 20.0)
                            let maxF = max(minF * 1.001, frequenciesHz.last ?? 20_000.0)
                            let minLog = log10(minF)
                            let maxLog = log10(maxF)

                            func xPos(_ f: Double) -> CGFloat {
                                let t = clamp((log10(max(f, 1.0)) - minLog) / (maxLog - minLog), 0, 1)
                                return inset + CGFloat(t) * plotW
                            }

                            func yPos(_ mag: Double) -> CGFloat {
                                let d = clamp(db(mag), minDb, maxDb)
                                let t = clamp((d - minDb) / (maxDb - minDb), 0, 1)
                                return inset + (1.0 - CGFloat(t)) * plotH
                            }

                            // Grid
                            // Keep 0 dB highlighted, and include ±40 dB ticks when the visible range extends that far.
                            var gridDb: [Double] = [-40, -30, -15, 0, 15, 30, 40]
                            if minDb > -39.5 { gridDb.removeFirst() }
                            if maxDb < 39.5 { gridDb.removeLast() }

                            for g in gridDb {
                                let t = clamp((g - minDb) / (maxDb - minDb), 0, 1)
                                let y = inset + (1.0 - t) * plotH
                                var path = Path()
                                path.move(to: CGPoint(x: inset, y: y))
                                path.addLine(to: CGPoint(x: inset + plotW, y: y))
                                ctx.stroke(path, with: .color(Color.secondary.opacity(g == 0 ? 0.35 : 0.18)), lineWidth: g == 0 ? 1.0 : 0.7)
                            }

                            let gridF: [Double] = [20, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000]
                            for f in gridF where f >= minF && f <= maxF {
                                let t = clamp((log10(f) - minLog) / (maxLog - minLog), 0, 1)
                                let x = inset + t * plotW
                                var path = Path()
                                path.move(to: CGPoint(x: x, y: inset))
                                path.addLine(to: CGPoint(x: x, y: inset + plotH))
                                ctx.stroke(path, with: .color(Color.secondary.opacity(0.12)), lineWidth: 0.7)
                            }

                            func strokeCurve(_ magnitudes: [Double], color: Color, lineWidth: CGFloat, dash: [CGFloat] = []) {
                                let n = min(frequenciesHz.count, magnitudes.count)
                                guard n >= 2 else { return }
                                var curve = Path()
                                curve.move(to: CGPoint(x: xPos(frequenciesHz[0]), y: yPos(magnitudes[0])))
                                for i in 1..<n {
                                    curve.addLine(to: CGPoint(x: xPos(frequenciesHz[i]), y: yPos(magnitudes[i])))
                                }
                                ctx.stroke(
                                    curve,
                                    with: .color(color),
                                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash)
                                )
                            }

                            // EQ-only (dashed), filter-only (dashed), and combined (main) curves.
                            if showsFilterReferenceCurves {
                                strokeCurve(eqMagnitudes, color: Color.green.opacity(0.7), lineWidth: 1.2, dash: [4, 3])
                                strokeCurve(filterMagnitudes, color: Color.orange.opacity(0.7), lineWidth: 1.1, dash: [3, 3])
                            }
                            strokeCurve(totalMagnitudes, color: Color.accentColor.opacity(1.0), lineWidth: 2.4)
                        }
                    }
            }
            .frame(height: 120)
        }
    }
}
