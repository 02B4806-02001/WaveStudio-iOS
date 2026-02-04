#if false
//
//  WaveformView.swift
//  Oscope
//
//  Created by lele li on 2026/1/31.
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
                    guard envelope.count >= 2 else { return }

                    let pairs = envelope.count / 2
                    let midY = size.height / 2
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

                    context.stroke(path, with: .color(strokeColor), lineWidth: 1.2)
                }
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .frame(height: height)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
