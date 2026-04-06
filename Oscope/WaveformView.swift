//
//  WaveformView.swift
//  Oscope
//
//  Restored from WaveformView-Recovery.swift
//

import SwiftUI

/// 简单波形视图：输入 envelope 数据（交错 [v0, v0, v1, v1...]），用“平均值点”连线绘制。
struct WaveformView: View {
    let title: String
    let envelope: [Float]
    var scale: Double = 1.0
    var gainDb: Double = 0.0
    var strokeColor: Color = .accentColor
    var height: CGFloat = 100
    var backgroundColor: Color = Color.secondary.opacity(0.10)
    var gridColor: Color = Color.primary.opacity(0.07)
    var centerLineColor: Color = Color.primary.opacity(0.14)
    var cornerRadius: CGFloat = 10
    var waveformLineWidth: CGFloat = 1.7
    var waveformOpacity: Double = 1.0

    private let gridLineCount: Int = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty {
                Text(title)
                    .font(.headline)
                    .padding(.bottom, 6)
            }

            GeometryReader { geo in
                let size = geo.size
                Canvas { context, _ in
                    let backgroundRect = CGRect(origin: .zero, size: size)
                    context.fill(
                        Path(roundedRect: backgroundRect, cornerRadius: cornerRadius),
                        with: .color(backgroundColor)
                    )

                    if gridLineCount > 1 {
                        let gridSpacing = size.height / CGFloat(gridLineCount - 1)
                        var gridPath = Path()
                        for index in 0..<gridLineCount {
                            let y = CGFloat(index) * gridSpacing
                            gridPath.move(to: CGPoint(x: 0, y: y))
                            gridPath.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(
                            gridPath,
                            with: .color(gridColor),
                            style: StrokeStyle(lineWidth: 0.45, lineCap: .round)
                        )
                    }

                    let midY = size.height / 2
                    var centerLine = Path()
                    centerLine.move(to: CGPoint(x: 0, y: midY))
                    centerLine.addLine(to: CGPoint(x: size.width, y: midY))
                    context.stroke(
                        centerLine,
                        with: .color(centerLineColor),
                        style: StrokeStyle(lineWidth: 0.7, lineCap: .round)
                    )

                    guard envelope.count >= 2 else { return }

                    let pairs = envelope.count / 2
                    let xStep = pairs > 1 ? (size.width / CGFloat(pairs - 1)) : 0
                    let gain = pow(10.0, gainDb / 20.0)

                    var path = Path()
                    for i in 0..<pairs {
                        let v = Double(envelope[i * 2]) * gain
                        let y = midY - CGFloat(v * scale) * (size.height * 0.45)
                        let x = CGFloat(i) * xStep
                        if i == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }

                    context.stroke(path, with: .color(strokeColor.opacity(waveformOpacity)), lineWidth: waveformLineWidth)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .frame(height: height)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}