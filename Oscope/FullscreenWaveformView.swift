import SwiftUI
import AVFoundation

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
    @State private var isVideoMode: Bool = false
    @StateObject private var camera = FullscreenCameraSessionController()
    @State private var cameraPermissionDeniedAlert: Bool = false
    @State private var miniWaveformDragStartCenter: CGPoint?
    @State private var miniWaveformDragTracking: Bool = false
    @State private var miniWaveformCenter: CGPoint?
    @State private var miniWaveformWidth: CGFloat = 320
    @State private var miniWaveformHeight: CGFloat = 72
    @State private var miniWaveformControlsExpanded: Bool = false
    @SceneStorage("fullscreenMiniWaveformCenterX") private var storedMiniWaveformCenterX: Double = -1
    @SceneStorage("fullscreenMiniWaveformCenterY") private var storedMiniWaveformCenterY: Double = -1
    @SceneStorage("fullscreenMiniWaveformTrailing") private var storedMiniWaveformTrailing: Double = -1
    @SceneStorage("fullscreenMiniWaveformBottom") private var storedMiniWaveformBottom: Double = -1

    private let miniWaveformMinWidth: CGFloat = 140
    private let miniWaveformMaxWidth: CGFloat = 500
    private let miniWaveformMinHeight: CGFloat = 48
    private let miniWaveformMaxHeight: CGFloat = 120
    private let miniWaveformWidthStep: CGFloat = 20
    private let miniWaveformHeightStep: CGFloat = 8
    private let miniWaveformRightInset: CGFloat = 16
    private let miniWaveformBottomInset: CGFloat = 72
    private let miniWaveformEdgeMargin: CGFloat = 0
    private let miniWaveformEdgeAnchorThreshold: CGFloat = 24

    private var miniWaveformCardSize: CGSize {
        CGSize(width: miniWaveformWidth, height: miniWaveformHeight)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                    .ignoresSafeArea()

                if isVideoMode {
                    FullscreenCameraPreviewView(session: camera.session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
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
                .opacity(isVideoMode ? 0 : 1)
                .padding(.trailing, 16)
                .padding(.top, 12)
                .zIndex(40)
            }
            .overlay {
                if isVideoMode {
                    GeometryReader { cardProxy in
                        let defaultCenter = defaultMiniWaveformCenter(in: cardProxy.size)
                        let center = miniWaveformCenter ?? restoredMiniWaveformCenter(in: cardProxy.size) ?? defaultCenter
                        WaveformView(
                            title: "",
                            envelope: audio.filteredWaveform,
                            scale: audio.filteredAmpScale,
                            gainDb: 0.0,
                            strokeColor: .white,
                            height: miniWaveformCardSize.height,
                            backgroundColor: .black.opacity(0.80),
                            gridColor: Color.white.opacity(0.06),
                            centerLineColor: Color.white.opacity(0.14),
                            cornerRadius: 10,
                            waveformLineWidth: 1.0,
                            waveformOpacity: 1.0
                        )
                        .frame(width: miniWaveformCardSize.width, height: miniWaveformCardSize.height)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                        )
                        .position(center)
                        .contentShape(Rectangle())
                        .gesture(miniWaveformDragGesture(in: cardProxy.size))
                        .accessibilityLabel("视频模式缩小波形")
                        .onAppear {
                            restoreMiniWaveformCenterIfNeeded(in: cardProxy.size)
                        }
                    }
                    .ignoresSafeArea()
                    .zIndex(10)
                }
            }
            .overlay(alignment: .trailing) {
                if isVideoMode {
                    miniWaveformControlPanel(screenSize: proxy.size)
                        .padding(.trailing, 10)
                        .offset(y: -28)
                        .zIndex(30)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button {
                    toggleVideoMode()
                } label: {
                    Image(systemName: isVideoMode ? "waveform.path.ecg" : "camera")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 34)
                        .background(.black.opacity(0.45), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .accessibilityLabel(isVideoMode ? "切换到波形模式" : "切换到视频模式")
                .padding(.trailing, 16)
                .padding(.bottom, 16)
                .zIndex(60)
            }
            .overlay(alignment: .topLeading) {
                Button {
                    dismissFullscreen()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.45), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.leading, 16)
                .padding(.top, 12)
                .zIndex(100)
            }
            .ignoresSafeArea()
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            previousTriggerEnabled = audio.triggerEnabled
            audio.triggerEnabled = true
            OrientationLock.shared.lockLandscape()
            miniWaveformDragStartCenter = nil
            miniWaveformDragTracking = false
            miniWaveformCenter = nil
            miniWaveformControlsExpanded = false
            miniWaveformWidth = 320
            miniWaveformHeight = 72
        }
        .onDisappear {
            camera.stop()
            audio.triggerEnabled = previousTriggerEnabled
            OrientationLock.shared.unlockDefault()
        }
        .alert("无法访问相机", isPresented: $cameraPermissionDeniedAlert) {
            Button("确定", role: .cancel) {}
        } message: {
            Text("请在系统设置中允许相机权限后再试。")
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

    private func toggleVideoMode() {
        if isVideoMode {
            isVideoMode = false
            miniWaveformControlsExpanded = false
            camera.stop()
            return
        }

        Task {
            let granted = await audio.ensureVideoPermission()
            await MainActor.run {
                if granted {
                    isVideoMode = true
                    camera.start()
                } else {
                    cameraPermissionDeniedAlert = true
                }
            }
        }
    }

    private func defaultMiniWaveformCenter(in screenSize: CGSize) -> CGPoint {
        CGPoint(
            x: screenSize.width - miniWaveformRightInset - miniWaveformCardSize.width / 2.0,
            y: screenSize.height - miniWaveformBottomInset - miniWaveformCardSize.height / 2.0
        )
    }

    private func clampedMiniWaveformCenter(_ proposed: CGPoint, in screenSize: CGSize) -> CGPoint {
        let halfW = miniWaveformCardSize.width / 2.0
        let halfH = miniWaveformCardSize.height / 2.0
        let minX = halfW + miniWaveformEdgeMargin
        let minY = halfH + miniWaveformEdgeMargin
        let maxX = max(minX, screenSize.width - halfW - miniWaveformEdgeMargin)
        let maxY = max(minY, screenSize.height - halfH - miniWaveformEdgeMargin)

        return CGPoint(
            x: min(max(proposed.x, minX), maxX),
            y: min(max(proposed.y, minY), maxY)
        )
    }

    private func clampMiniWaveformSizeIfNeeded(in screenSize: CGSize) {
        miniWaveformWidth = min(max(miniWaveformWidth, miniWaveformMinWidth), miniWaveformMaxWidth)
        miniWaveformHeight = min(max(miniWaveformHeight, miniWaveformMinHeight), miniWaveformMaxHeight)
    }

    private func restoredMiniWaveformCenter(in screenSize: CGSize) -> CGPoint? {
        guard storedMiniWaveformCenterX >= 0, storedMiniWaveformCenterY >= 0 else { return nil }
        return clampedMiniWaveformCenter(
            CGPoint(x: storedMiniWaveformCenterX, y: storedMiniWaveformCenterY),
            in: screenSize
        )
    }

    private func restoredMiniWaveformCornerAnchor(in screenSize: CGSize) -> CGPoint? {
        guard storedMiniWaveformTrailing >= 0, storedMiniWaveformBottom >= 0 else { return nil }
        return clampedMiniWaveformCenter(
            CGPoint(
                x: screenSize.width - CGFloat(storedMiniWaveformTrailing) - miniWaveformCardSize.width / 2.0,
                y: screenSize.height - CGFloat(storedMiniWaveformBottom) - miniWaveformCardSize.height / 2.0
            ),
            in: screenSize
        )
    }

    private func persistMiniWaveformCenter(_ center: CGPoint?) {
        guard let center else {
            storedMiniWaveformCenterX = -1
            storedMiniWaveformCenterY = -1
            storedMiniWaveformTrailing = -1
            storedMiniWaveformBottom = -1
            return
        }
        storedMiniWaveformCenterX = Double(center.x)
        storedMiniWaveformCenterY = Double(center.y)
    }

    private func persistMiniWaveformCornerAnchorIfNeeded(center: CGPoint, in screenSize: CGSize) {
        let halfW = miniWaveformCardSize.width / 2.0
        let halfH = miniWaveformCardSize.height / 2.0
        let trailing = screenSize.width - (center.x + halfW)
        let bottom = screenSize.height - (center.y + halfH)

        if trailing <= miniWaveformEdgeAnchorThreshold {
            storedMiniWaveformTrailing = Double(max(trailing, 0))
        } else {
            storedMiniWaveformTrailing = -1
        }

        if bottom <= miniWaveformEdgeAnchorThreshold {
            storedMiniWaveformBottom = Double(max(bottom, 0))
        } else {
            storedMiniWaveformBottom = -1
        }
    }

    private func persistMiniWaveformPlacement(_ center: CGPoint?, in screenSize: CGSize) {
        guard let center else {
            persistMiniWaveformCenter(nil)
            return
        }
        persistMiniWaveformCenter(center)
        persistMiniWaveformCornerAnchorIfNeeded(center: center, in: screenSize)
    }

    private func restoreMiniWaveformCenterIfNeeded(in screenSize: CGSize) {
        guard miniWaveformCenter == nil else { return }
        if let restored = restoredMiniWaveformCornerAnchor(in: screenSize) ?? restoredMiniWaveformCenter(in: screenSize) {
            miniWaveformCenter = restored
        } else {
            miniWaveformCenter = defaultMiniWaveformCenter(in: screenSize)
        }
        persistMiniWaveformPlacement(miniWaveformCenter, in: screenSize)
    }

    private func adjustedMiniWaveformCenter(for oldSize: CGSize, newSize: CGSize, in screenSize: CGSize) -> CGPoint {
        let currentCenter = miniWaveformCenter ?? restoredMiniWaveformCornerAnchor(in: screenSize) ?? restoredMiniWaveformCenter(in: screenSize) ?? defaultMiniWaveformCenter(in: screenSize)
        let oldRect = CGRect(
            x: currentCenter.x - oldSize.width / 2.0,
            y: currentCenter.y - oldSize.height / 2.0,
            width: oldSize.width,
            height: oldSize.height
        )

        let leftDistance = oldRect.minX
        let rightDistance = screenSize.width - oldRect.maxX
        let topDistance = oldRect.minY
        let bottomDistance = screenSize.height - oldRect.maxY
        let keepRightEdge = storedMiniWaveformTrailing >= 0 || rightDistance <= miniWaveformEdgeAnchorThreshold
        let keepBottomEdge = storedMiniWaveformBottom >= 0 || bottomDistance <= miniWaveformEdgeAnchorThreshold

        var proposed = currentCenter

        if keepRightEdge {
            let trailing = storedMiniWaveformTrailing >= 0 ? CGFloat(storedMiniWaveformTrailing) : rightDistance
            proposed.x = screenSize.width - trailing - newSize.width / 2.0
        } else if leftDistance <= miniWaveformEdgeAnchorThreshold {
            proposed.x = oldRect.minX + newSize.width / 2.0
        }

        if keepBottomEdge {
            let bottom = storedMiniWaveformBottom >= 0 ? CGFloat(storedMiniWaveformBottom) : bottomDistance
            proposed.y = screenSize.height - bottom - newSize.height / 2.0
        } else if topDistance <= miniWaveformEdgeAnchorThreshold {
            proposed.y = oldRect.minY + newSize.height / 2.0
        }

        return clampedMiniWaveformCenter(proposed, in: screenSize)
    }

    private func adjustMiniWaveformWidth(by delta: CGFloat, in screenSize: CGSize) {
        let oldSize = miniWaveformCardSize
        miniWaveformWidth = min(max(miniWaveformWidth + delta, miniWaveformMinWidth), miniWaveformMaxWidth)
        miniWaveformCenter = adjustedMiniWaveformCenter(for: oldSize, newSize: miniWaveformCardSize, in: screenSize)
        persistMiniWaveformPlacement(miniWaveformCenter, in: screenSize)
    }

    private func adjustMiniWaveformHeight(by delta: CGFloat, in screenSize: CGSize) {
        let oldSize = miniWaveformCardSize
        miniWaveformHeight = min(max(miniWaveformHeight + delta, miniWaveformMinHeight), miniWaveformMaxHeight)
        miniWaveformCenter = adjustedMiniWaveformCenter(for: oldSize, newSize: miniWaveformCardSize, in: screenSize)
        persistMiniWaveformPlacement(miniWaveformCenter, in: screenSize)
    }

    private func miniWaveformControlPanel(screenSize: CGSize) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            Button {
                miniWaveformControlsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: miniWaveformControlsExpanded ? "chevron.right" : "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text(miniWaveformControlsExpanded ? "收起" : "展开")
                        .font(.system(.footnote, design: .monospaced).weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.black.opacity(0.48), in: Capsule())
            }
            .buttonStyle(.plain)

            if miniWaveformControlsExpanded {
                VStack(alignment: .trailing, spacing: 6) {
                    sizeControlRow(
                        title: "宽",
                        valueText: String(format: "%.0f", miniWaveformWidth),
                        minusAction: { adjustMiniWaveformWidth(by: -miniWaveformWidthStep, in: screenSize) },
                        plusAction: { adjustMiniWaveformWidth(by: miniWaveformWidthStep, in: screenSize) }
                    )

                    sizeControlRow(
                        title: "长",
                        valueText: String(format: "%.0f", miniWaveformHeight),
                        minusAction: { adjustMiniWaveformHeight(by: -miniWaveformHeightStep, in: screenSize) },
                        plusAction: { adjustMiniWaveformHeight(by: miniWaveformHeightStep, in: screenSize) }
                    )

                    sizeControlRow(
                        title: "缩放",
                        valueText: String(format: "%.1fx", audio.filteredAmpScale),
                        minusAction: { adjustMiniWaveformZoom(direction: -1, screenSize: screenSize) },
                        plusAction: { adjustMiniWaveformZoom(direction: 1, screenSize: screenSize) }
                    )

                    sizeControlRow(
                        title: "时间",
                        valueText: String(format: "%.0fms", windowMs),
                        minusAction: { adjustMiniWaveformWindow(direction: -1, screenSize: screenSize) },
                        plusAction: { adjustMiniWaveformWindow(direction: 1, screenSize: screenSize) }
                    )
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func sizeControlRow(title: String, valueText: String, minusAction: @escaping () -> Void, plusAction: @escaping () -> Void) -> some View {
        HStack(spacing: 2) {
            Text(title)
                .font(.system(.footnote, design: .monospaced).weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 36, alignment: .leading)

            Button(action: minusAction) {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)

            Text(valueText)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(minWidth: 40, alignment: .trailing)

            Button(action: plusAction) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
    }

    private func adjustMiniWaveformZoom(direction: Int, screenSize: CGSize) {
        let next = direction < 0 ? previousMiniWaveformZoom(from: audio.filteredAmpScale) : nextMiniWaveformZoom(from: audio.filteredAmpScale)
        let clamped = min(max(next, 0.6), 30.0)
        filteredAmpScale = clamped
        audio.filteredAmpScale = clamped
        filteredAmpSliderValue = normalizedLogValue(for: clamped, minValue: minFilteredAmpScale, maxValue: maxFilteredAmpScale)
        clampMiniWaveformSizeIfNeeded(in: screenSize)
    }

    private func adjustMiniWaveformWindow(direction: Int, screenSize: CGSize) {
        let next = direction < 0 ? previousMiniWaveformWindow(from: windowMs) : nextMiniWaveformWindow(from: windowMs)
        let clamped = min(max(next, 5.0), 120.0)
        windowMs = clamped
        audio.windowMs = clamped
        timeSliderValue = normalizedLogValue(for: clamped, minValue: minWindowMs, maxValue: maxWindowMs)
        clampMiniWaveformSizeIfNeeded(in: screenSize)
    }

    private func normalizedLogValue(for value: Double, minValue: Double, maxValue: Double) -> Double {
        let minLog = log(minValue)
        let maxLog = log(maxValue)
        return (log(value) - minLog) / (maxLog - minLog)
    }

    private func nextMiniWaveformZoom(from current: Double) -> Double {
        let steps: [Double] = [0.6, 0.8, 1.0, 1.4, 1.8, 2.2, 2.8, 3.4, 4.2, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 12.0, 14.0, 16.0, 18.0, 20.0, 22.0, 24.0, 26.0, 28.0, 30.0]
        return steps.first { $0 > current + 0.0001 } ?? 30.0
    }

    private func previousMiniWaveformZoom(from current: Double) -> Double {
        let steps: [Double] = [0.6, 0.8, 1.0, 1.4, 1.8, 2.2, 2.8, 3.4, 4.2, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 12.0, 14.0, 16.0, 18.0, 20.0, 22.0, 24.0, 26.0, 28.0, 30.0]
        return steps.last { $0 < current - 0.0001 } ?? 0.6
    }

    private func nextMiniWaveformWindow(from current: Double) -> Double {
        let minValue = 5.0
        let maxValue = 120.0
        let segments = 40.0
        let minLog = log(minValue)
        let maxLog = log(maxValue)
        let step = (maxLog - minLog) / segments
        let index = Int(round((log(current) - minLog) / step))
        let nextIndex = min(index + 1, Int(segments))
        return exp(minLog + step * Double(nextIndex))
    }

    private func previousMiniWaveformWindow(from current: Double) -> Double {
        let minValue = 5.0
        let maxValue = 120.0
        let segments = 40.0
        let minLog = log(minValue)
        let maxLog = log(maxValue)
        let step = (maxLog - minLog) / segments
        let index = Int(round((log(current) - minLog) / step))
        let prevIndex = max(index - 1, 0)
        return exp(minLog + step * Double(prevIndex))
    }

    private func miniWaveformDragGesture(in screenSize: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if !miniWaveformDragTracking {
                    let currentCardCenter = miniWaveformCenter ?? defaultMiniWaveformCenter(in: screenSize)
                    let cardRect = CGRect(
                        x: currentCardCenter.x - miniWaveformCardSize.width / 2.0,
                        y: currentCardCenter.y - miniWaveformCardSize.height / 2.0,
                        width: miniWaveformCardSize.width,
                        height: miniWaveformCardSize.height
                    )
                    guard cardRect.insetBy(dx: -8, dy: -8).contains(value.startLocation) else { return }
                    miniWaveformDragTracking = true
                    miniWaveformDragStartCenter = miniWaveformCenter ?? defaultMiniWaveformCenter(in: screenSize)
                }
                guard miniWaveformDragTracking else { return }
                guard let start = miniWaveformDragStartCenter else { return }
                let proposed = CGPoint(
                    x: start.x + value.translation.width,
                    y: start.y + value.translation.height
                )
                miniWaveformCenter = clampedMiniWaveformCenter(proposed, in: screenSize)
                persistMiniWaveformPlacement(miniWaveformCenter, in: screenSize)
            }
            .onEnded { _ in
                miniWaveformDragStartCenter = nil
                miniWaveformDragTracking = false
            }
     }
}

private struct FullscreenCameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> FullscreenCameraContainerView {
        let view = FullscreenCameraContainerView()
        view.previewLayer?.session = session
        view.previewLayer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: FullscreenCameraContainerView, context: Context) {
        if uiView.previewLayer?.session !== session {
            uiView.previewLayer?.session = session
        }
        uiView.previewLayer?.frame = uiView.bounds
    }
}

private final class FullscreenCameraContainerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer? {
        self.layer as? AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
        previewLayer?.videoGravity = .resizeAspect
        if let connection = previewLayer?.connection, connection.isVideoOrientationSupported {
            connection.videoOrientation = .landscapeRight
        }
    }
}

private final class FullscreenCameraSessionController: ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.st.Oscope.fullscreenCameraSession")
    private var configured = false

    func start() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                self.configureSession()
            }
            guard self.configured, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .hd1280x720

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
            }
        } catch {
            return
        }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        if session.canAddOutput(output) {
            session.addOutput(output)
        }

        configured = true
    }
}
