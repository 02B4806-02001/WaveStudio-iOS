import SwiftUI

struct FullscreenWaveformView: View {
    @ObservedObject var audio: AudioEngineManager
    @Binding var isPresented: Bool
    @Binding var windowMs: Double
    @Binding var timeSliderValue: Double
    @Binding var filteredAmpScale: Double
    @Binding var filteredAmpSliderValue: Double

    let minWindowMs: Double
    let maxWindowMs: Double
    let minFilteredAmpScale: Double
    let maxFilteredAmpScale: Double
    let quantizeScale: (Double) -> Double

    @State private var dragStartTimeSlider: Double?
    @State private var dragStartFilteredAmpSlider: Double?
    @State private var dragLockedAxis: Axis?
    @State private var previousTriggerEnabled: Bool = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                    .ignoresSafeArea()

                WaveformView(
                    title: "",
                    envelope: audio.filteredWaveform,
                    scale: audio.filteredAmpScale,
                    gainDb: 0.0,
                    strokeColor: .white,
                    height: max(proxy.size.height, 1),
                    backgroundColor: .black,
                    gridColor: Color.white.opacity(0.10),
                    centerLineColor: Color.white.opacity(0.22),
                    cornerRadius: 0
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(fullscreenGesture)
            }
            .overlay(alignment: .topLeading) {
                Button {
                    dismissFullscreen()
                } label: {
                    Label("退出", systemImage: "xmark.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.45), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.leading, 16)
                .padding(.top, 12)
            }
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(String(format: "%.0f ms", windowMs))
                    Text(String(format: "%.1fx", filteredAmpScale))
                }
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.35), in: Capsule())
                .padding(.trailing, 16)
                .padding(.top, 12)
            }
            .ignoresSafeArea()
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            previousTriggerEnabled = audio.triggerEnabled
            audio.triggerEnabled = true
            OrientationLock.shared.lockLandscape()
        }
        .onDisappear {
            audio.triggerEnabled = previousTriggerEnabled
            OrientationLock.shared.unlockDefault()
        }
    }

    private var fullscreenGesture: some Gesture {
        DragGesture()
            .onChanged { g in
                if dragLockedAxis == nil {
                    if abs(g.translation.width) > abs(g.translation.height) {
                        dragLockedAxis = .horizontal
                    } else if abs(g.translation.height) > abs(g.translation.width) {
                        dragLockedAxis = .vertical
                    }
                }

                if dragLockedAxis == .horizontal {
                    if dragStartTimeSlider == nil { dragStartTimeSlider = timeSliderValue }
                    if let start = dragStartTimeSlider {
                        let delta = g.translation.width / 1000.0
                        timeSliderValue = min(max(start + delta, 0.0), 1.0)
                        let minLog = log(minWindowMs)
                        let maxLog = log(maxWindowMs)
                        let logValue = minLog + (maxLog - minLog) * timeSliderValue
                        windowMs = exp(logValue)
                        audio.windowMs = windowMs
                    }
                }

                if dragLockedAxis == .vertical {
                    if dragStartFilteredAmpSlider == nil { dragStartFilteredAmpSlider = filteredAmpSliderValue }
                    if let start = dragStartFilteredAmpSlider {
                        let delta = -g.translation.height / 600.0
                        let value = min(max(start + delta, 0.0), 1.0)
                        filteredAmpSliderValue = value
                        let minLog = log(minFilteredAmpScale)
                        let maxLog = log(maxFilteredAmpScale)
                        let logValue = minLog + (maxLog - minLog) * value
                        filteredAmpScale = quantizeScale(exp(logValue))
                        audio.filteredAmpScale = filteredAmpScale
                    }
                }
            }
            .onEnded { _ in
                dragStartTimeSlider = nil
                dragStartFilteredAmpSlider = nil
                dragLockedAxis = nil
            }
    }

    private func dismissFullscreen() {
        isPresented = false
    }
}
