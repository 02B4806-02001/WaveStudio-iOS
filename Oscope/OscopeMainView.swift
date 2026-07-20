import SwiftUI
import AVFoundation

private struct OscopeRecordButtonFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct OscopeMainView: View {
    // Integer-only order steps
    private let orderSteps: [Int] = Array(1...8)
    private let showsTopDebugInfo = false
    private let mainControlButtonStyle = OscopeFlatButtonStyle()
    private let mainProminentControlButtonStyle = OscopeFlatButtonStyle(variant: .active)
    private let filteredGainDisplayMinMultiplier: Double = 0.02

    @State private var windowMs: Double = 25
    @State private var timeSliderValue: Double = 0.0
    private let minWindowMs: Double = 5
    private let maxWindowMs: Double = 120

    @State private var ampScale: Double = 1.0
    @State private var ampSliderValue: Double = 0.0
    private let minAmpScale: Double = 0.5
    private let maxAmpScale: Double = 30.0

    @State private var filteredAmpScale: Double = 1.0
    @State private var filteredAmpSliderValue: Double = 0.0
    private let minFilteredAmpScale: Double = 0.5
    private let maxFilteredAmpScale: Double = 30.0

    @State private var lowPassEnabled: Bool = true
    @State private var highPassEnabled: Bool = true

    @State private var lowPassOrder: Int = 1
    @State private var highPassOrder: Int = 1

    @State private var lowPassCutoffHz: Double = 20_000
    @State private var highPassCutoffHz: Double = 20

    @State private var lowPassSliderValue: Double = 0.0
    @State private var highPassSliderValue: Double = 0.0
    @State private var lowPassInverseSliderValue: Double = 0.0
    @State private var highPassInverseSliderValue: Double = 0.0
    @State private var lowPassInverseOrder: Int = 1
    @State private var highPassInverseOrder: Int = 1

    private let minLowPassCutoff: Double = 600
    private let maxLowPassCutoff: Double = 30_000

    private let minHighPassCutoff: Double = 20
    private let maxHighPassCutoff: Double = 10_000

    private let minLowPassInverseCutoff: Double = 100
    private let maxLowPassInverseCutoff: Double = 30_000

    private let minHighPassInverseCutoff: Double = 20
    private let maxHighPassInverseCutoff: Double = 10_000

    @StateObject private var audio = AudioEngineManager()
    @State private var showAudioImporter: Bool = false
    @State private var importedAudioURL: URL?
    @State private var importedAudioName: String = ""
    @State private var importedAudioDurationSeconds: Double = 0
    @State private var importedAudioPositionSeconds: Double = 0
    @State private var isImportedAudioPlaying: Bool = false
    @State private var importedAudioErrorText: String?
    @State private var importedAudioPlaybackTask: Task<Void, Never>?
    @State private var importedAudioPlaybackSessionID: UUID = UUID()

    @State private var showRecordings: Bool = false
    @State private var showRecordingPanel: Bool = false
    @State private var recordingButtonFrame: CGRect = .zero
    @State private var filteredSampleConsumerID: UUID?
    @State private var isClosingVideoRecorder = false
    @State private var showFullscreenWaveform: Bool = false
    @State private var showGainSettings: Bool = false

    // Switch between Digital / Analog UI
    @State private var filterControlMode: FilterControlMode = .digital
    private enum FilterControlMode: String, CaseIterable, Identifiable {
        case digital = "数字控制"
        case analog = "模拟电路"
        var id: String { rawValue }
    }

    // EQ UI state
    @State private var selectedEQBandIndex: Int = 0

    // 新增：低高通控制组展开状态
    @State private var showLowPassControls: Bool = false
    @State private var showHighPassControls: Bool = false
    @State private var showLowPassInverseControls: Bool = false
    @State private var showHighPassInverseControls: Bool = false

    // 新增：波形显示设置展开状态
    @State private var showWaveformControls: Bool = false
    @State private var triggerEnabled: Bool = true
    @State private var triggerSourceMode: AudioEngineManager.TriggerSourceMode = .output

    // Waveform Gesture State
    @State private var dragStartTimeSlider: Double?
    @State private var dragStartAmpSlider: Double?
    @State private var dragStartFilteredAmpSlider: Double?
    // Split locking state to avoid conflicts
    @State private var rawDragLockedAxis: Axis?
    @State private var filteredDragLockedAxis: Axis?

    // 新增：均衡器展开状态（默认折叠）
    @State private var showEQControls: Bool = true

    // 新增：原始波形高度（用于动态调整波形视图高度）
    @State private var rawWaveformHeight: Double = 70
    @State private var filteredWaveformHeight: Double = 120

    // Extra high-pass slider states (20Hz - 1000Hz)
    @State private var extraHighPassSliderValues: [Double] = Array(repeating: 0.0, count: 8)
    // Extra low-pass slider states (600Hz - 30000Hz)
    @State private var extraLowPassSliderValues: [Double] = Array(repeating: 1.0, count: 8)
    // Extra low-pass inverse slider states
    @State private var extraLowPassInverseSliderValues: [Double] = Array(repeating: 1.0, count: 8)
    // Extra high-pass inverse slider states
    @State private var extraHighPassInverseSliderValues: [Double] = Array(repeating: 1.0, count: 8)

    // Extra high-pass mapping
    private static let extraHpMin: Double = 20
    private static let extraHpMax: Double = 2000

    private static func extraHpHzFromSlider(_ s: Double) -> Double {
        let s = min(max(s, 0.0), 1.0)
        let minLog = log10(Self.extraHpMin)
        let maxLog = log10(Self.extraHpMax)
        let logVal = minLog + (maxLog - minLog) * s
        return pow(10.0, logVal)
    }

    private static func extraHpSliderFromHz(_ hz: Double) -> Double {
        let clamped = min(max(hz, Self.extraHpMin), Self.extraHpMax)
        let minLog = log10(Self.extraHpMin)
        let maxLog = log10(Self.extraHpMax)
        return (log10(clamped) - minLog) / (maxLog - minLog)
    }

    init() {
        // 初始化滑块与数值之间的对数映射
        let wMinLog = log(minWindowMs)
        let wMaxLog = log(maxWindowMs)
        let wCurLog = log(windowMs)
        _timeSliderValue = State(initialValue: (wCurLog - wMinLog) / (wMaxLog - wMinLog))

        let aMinLog = log(minAmpScale)
        let aMaxLog = log(maxAmpScale)
        let aCurLog = log(ampScale)
        _ampSliderValue = State(initialValue: (aCurLog - aMinLog) / (aMaxLog - aMinLog))

        let faMinLog = log(minFilteredAmpScale)
        let faMaxLog = log(maxFilteredAmpScale)
        let faCurLog = log(filteredAmpScale)
        _filteredAmpSliderValue = State(initialValue: (faCurLog - faMinLog) / (faMaxLog - faMinLog))

        // Low-pass slider: initialize using the same mapping that drives runtime updates.
        _lowPassSliderValue = State(initialValue: lowPassSliderFromHz(lowPassCutoffHz))
        _highPassSliderValue = State(initialValue: highPassSliderFromHz(highPassCutoffHz))
        _lowPassInverseSliderValue = State(initialValue: lowPassInverseSliderFromHz(audio.lowPassInverseCutoffHz))
        _highPassInverseSliderValue = State(initialValue: highPassInverseSliderFromHz(audio.highPassInverseCutoffHz))
        _lowPassInverseOrder = State(initialValue: audio.lowPassInverseOrder)
        _highPassInverseOrder = State(initialValue: audio.highPassInverseOrder)

        // Initialize extra HP slider values – default to minimum to avoid influencing main cutoff
        let defaultExtraHay = Self.extraHpMin   // <-- 改为固定 30 Hz

        var extraHpVals = [Double]()
        for _ in 0..<8 {
            extraHpVals.append(Self.extraHpSliderFromHz(defaultExtraHay))
        }
        _extraHighPassSliderValues = State(initialValue: extraHpVals)

        // Initialize extra LP slider values – default to max (30000Hz)
        _extraLowPassSliderValues = State(initialValue: Array(repeating: 1.0, count: 8))
    }

    var body: some View {
        mainContent
            .modifier(OscopeMainViewEventModifiers(view: self))
    }

    private var mainContent: some View {
        VStack(spacing: 12) {
            HStack {
                Text("WaveStudio")
                    .font(.title3.weight(.semibold).monospaced())
                Spacer()

                HStack(spacing: 10) {
                    Button {
                        showGainSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("增益设置")

                    Button {
                        showAudioImporter = true
                    } label: {
                        Image(systemName: "waveform")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(importedAudioURL == nil ? Color.primary : Color.blue)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("导入录音文件")

                    Button {
                        showFullscreenWaveform = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("全屏模式")

                    AudioRoutePicker()
                        .frame(width: 28, height: 28)
                        .accessibilityLabel("选择输出设备")
                }
            }

            if let importedAudioURL {
                HStack(spacing: 8) {
                    Image(systemName: isImportedAudioPlaying ? "play.circle.fill" : "waveform")
                        .foregroundStyle(isImportedAudioPlaying ? .blue : .secondary)
                    Text(importedAudioName.isEmpty ? importedAudioURL.lastPathComponent : importedAudioName)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                    Text(String(format: "%.1f / %.1f s", importedAudioPositionSeconds, importedAudioDurationSeconds))
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let importedAudioErrorText, !importedAudioErrorText.isEmpty {
                Text(importedAudioErrorText)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 4) {
                HStack {
                    (Text("INPUT  ") +
                     Text(String(format: "%.1fx", ampScale)).font(.system(.headline, design: .monospaced)) +
                     Text(""))
                        .font(.headline)
                    Spacer()
                    Text(String(format: "H %.0f", rawWaveformHeight))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Stepper(value: $rawWaveformHeight, in: 60...180, step: 10) {
                        EmptyView()
                    }
                    .labelsHidden()
                }
                .padding(.bottom, -2)

                WaveformView(
                    title: "",
                    envelope: audio.rawWaveform,
                    scale: audio.ampScale,
                    height: CGFloat(rawWaveformHeight)
                )
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            if rawDragLockedAxis == nil {
                                if abs(g.translation.width) > abs(g.translation.height) {
                                    rawDragLockedAxis = .horizontal
                                } else if abs(g.translation.height) > abs(g.translation.width) {
                                    rawDragLockedAxis = .vertical
                                }
                            }

                            if rawDragLockedAxis == .horizontal {
                                if dragStartTimeSlider == nil { dragStartTimeSlider = timeSliderValue }
                                if let start = dragStartTimeSlider {
                                    let delta = g.translation.width / 1000.0
                                    timeSliderValue = min(max(start + delta, 0.0), 1.0)
                                }
                            }

                            if rawDragLockedAxis == .vertical {
                                if dragStartAmpSlider == nil { dragStartAmpSlider = ampSliderValue }
                                if let start = dragStartAmpSlider {
                                    let delta = -g.translation.height / 600.0
                                    let val = start + delta
                                    ampSliderValue = min(max(val, 0.0), 1.0)
                                }
                            }
                        }
                        .onEnded { _ in
                            dragStartTimeSlider = nil
                            dragStartAmpSlider = nil
                            rawDragLockedAxis = nil
                        }
                )

                HStack {
                    (Text("OUTPUT  ") +
                     Text(String(format: "%.1fx", filteredAmpScale)).font(.system(.headline, design: .monospaced)) +
                     Text(""))
                        .font(.headline)
                    Spacer()
                    Text(String(format: "H %.0f", filteredWaveformHeight))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Stepper(value: $filteredWaveformHeight, in: 60...180, step: 10) {
                        EmptyView()
                    }
                    .labelsHidden()
                }
                .padding(.bottom, -2)

                WaveformView(
                    title: "",
                    envelope: audio.filteredWaveform,
                    scale: audio.filteredAmpScale,
                    gainDb: 0.0,
                    strokeColor: .red,
                    height: CGFloat(filteredWaveformHeight)
                )
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            if filteredDragLockedAxis == nil {
                                if abs(g.translation.width) > abs(g.translation.height) {
                                    filteredDragLockedAxis = .horizontal
                                } else if abs(g.translation.height) > abs(g.translation.width) {
                                    filteredDragLockedAxis = .vertical
                                }
                            }

                            if filteredDragLockedAxis == .horizontal {
                                if dragStartTimeSlider == nil { dragStartTimeSlider = timeSliderValue }
                                if let start = dragStartTimeSlider {
                                    let delta = g.translation.width / 1000.0
                                    timeSliderValue = min(max(start + delta, 0.0), 1.0)
                                }
                            }

                            if filteredDragLockedAxis == .vertical {
                                if dragStartFilteredAmpSlider == nil { dragStartFilteredAmpSlider = filteredAmpSliderValue }
                                if let start = dragStartFilteredAmpSlider {
                                    let delta = -g.translation.height / 600.0
                                    let val = start + delta
                                    filteredAmpSliderValue = min(max(val, 0.0), 1.0)
                                }
                            }
                        }
                        .onEnded { _ in
                            dragStartTimeSlider = nil
                            dragStartFilteredAmpSlider = nil
                            filteredDragLockedAxis = nil
                        }
                )
            }

            headerControls

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    timeAndZoomSection
                    filterSection
                    eqSection
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal)
        .padding(.bottom)
        .padding(.top, 6)
        .coordinateSpace(name: "oscopeMainView")
        .onPreferenceChange(OscopeRecordButtonFrameKey.self) { frame in
            if frame != .zero { recordingButtonFrame = frame }
        }
        .overlay {
            if showRecordingPanel, recordingButtonFrame != .zero {
                ZStack {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                                showRecordingPanel = false
                            }
                        }

                    RecordingPopover(audio: audio, isPresented: $showRecordingPanel)
                        .fixedSize()
                        .position(
                            x: recordingButtonFrame.midX,
                            y: max(80, recordingButtonFrame.minY - 116)
                        )
                }
                .zIndex(1000)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("")
        .sheet(isPresented: $showRecordings) {
            NavigationStack {
                RecordingListView(audio: audio)
                    .navigationTitle("录音")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") {
                                showRecordings = false
                            }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showFullscreenWaveform) {
            FullscreenWaveformView(
                audio: audio,
                isPresented: $showFullscreenWaveform,
                windowMs: $windowMs,
                timeSliderValue: $timeSliderValue,
                filteredAmpScale: $filteredAmpScale,
                filteredAmpSliderValue: $filteredAmpSliderValue,
                minWindowMs: minWindowMs,
                maxWindowMs: maxWindowMs,
                minFilteredAmpScale: minFilteredAmpScale,
                maxFilteredAmpScale: maxFilteredAmpScale,
                quantizeScale: quantizeScale
            )
        }
        .sheet(isPresented: $showGainSettings) {
            GainSettingsView(audio: audio)
                .presentationDetents([.height(240)])
                .presentationDragIndicator(.visible)
        }
    }

    fileprivate func applyEventModifiers<V: View>(to view: V) -> some View {
        applyImporterModifiers(to: applyStateSyncModifiers(to: view))
    }

    fileprivate func applyStateSyncModifiers<V: View>(to view: V) -> some View {
        view
            .onAppear {
                audio.windowMs = windowMs
                audio.ampScale = ampScale
                audio.filteredAmpScale = filteredAmpScale
                audio.resetFilteredGainDb()
                audio.triggerEnabled = triggerEnabled
                triggerSourceMode = audio.triggerSourceMode
                audio.triggerSourceMode = triggerSourceMode

                audio.lowPassEnabled = true
                audio.highPassEnabled = true
                audio.lowPassOrder = lowPassOrder
                audio.highPassOrder = highPassOrder
                audio.lowPassCutoffHz = lowPassCutoffHz
                audio.highPassCutoffHz = highPassCutoffHz

                for i in 0..<8 {
                    if i < extraHighPassSliderValues.count, i < audio.highPassExtraCutoffs.count {
                        let hz = Self.extraHpHzFromSlider(extraHighPassSliderValues[i])
                        audio.highPassExtraCutoffs[i] = (hz * 10).rounded() / 10
                    }
            999    }

                audio.reloadRecordingsFromDisk()
            }
            .onChange(of: lowPassOrder) { oldOrder, newOrder in
                audio.lowPassOrder = newOrder

                if newOrder > oldOrder {
                    let startIdx = max(0, oldOrder - 1)
                    let endIdx = max(0, newOrder - 1)
                    for i in startIdx..<endIdx {
                        if i < audio.lowPassExtraCutoffs.count {
                            audio.lowPassExtraCutoffs[i] = 30000
                        }
                        if i < extraLowPassSliderValues.count {
                            extraLowPassSliderValues[i] = 1.0
                        }
                    }
                }
            }
            .onChange(of: highPassOrder) { oldOrder, newOrder in
                audio.highPassOrder = newOrder

                if newOrder > oldOrder {
                    // 新增的额外级始终使用最低截止频率 30 Hz，不跟随主截止频率
                    var targetHz = Self.extraHpMin   // <-- 改为最低
                    targetHz = quantizeHighPassCutoffHz(targetHz)
                    let targetSliderVal = Self.extraHpSliderFromHz(targetHz)
                    let startIdx = max(0, oldOrder - 1)
                    let endIdx = max(0, newOrder - 1)

                    for i in startIdx..<endIdx {
                        if i < extraHighPassSliderValues.count {
                            extraHighPassSliderValues[i] = targetSliderVal
                            if i < audio.highPassExtraCutoffs.count {
                                audio.highPassExtraCutoffs[i] = (targetHz * 10).rounded() / 10
                            }
                        }
                    }
                }
            }
            .onChange(of: lowPassInverseOrder) { oldOrder, newOrder in
                if newOrder > oldOrder {
                    let startIdx = max(0, oldOrder - 1)
                    let endIdx = max(0, newOrder - 1)
                    for i in startIdx..<endIdx {
                        if i < audio.lowPassInverseExtraCutoffs.count {
                            audio.lowPassInverseExtraCutoffs[i] = 30000
                        }
                        if i < extraLowPassInverseSliderValues.count {
                            extraLowPassInverseSliderValues[i] = 1.0
                        }
                    }
                }
            }
            .onChange(of: highPassInverseOrder) { oldOrder, newOrder in
                if newOrder > oldOrder {
                    let startIdx = max(0, oldOrder - 1)
                    let endIdx = max(0, newOrder - 1)
                    for i in startIdx..<endIdx {
                        if i < audio.highPassInverseExtraCutoffs.count {
                            audio.highPassInverseExtraCutoffs[i] = 20
                        }
                        if i < extraHighPassInverseSliderValues.count {
                            extraHighPassInverseSliderValues[i] = 0.0
                        }
                    }
                }
            }
            .onChange(of: lowPassCutoffHz) { _, v in audio.lowPassCutoffHz = v }
            .onChange(of: highPassCutoffHz) { _, v in audio.highPassCutoffHz = v }
            .onChange(of: timeSliderValue) { _, newValue in
                let minLog = log(minWindowMs)
                let maxLog = log(maxWindowMs)
                let logValue = minLog + (maxLog - minLog) * newValue
                windowMs = exp(logValue)
                audio.windowMs = windowMs
            }
            .onChange(of: ampSliderValue) { _, newValue in
                let minLog = log(minAmpScale)
                let maxLog = log(maxAmpScale)
                let logValue = minLog + (maxLog - minLog) * newValue
                ampScale = quantizeScale(exp(logValue))
                audio.ampScale = ampScale
            }
            .onChange(of: filteredAmpSliderValue) { _, newValue in
                let minLog = log(minFilteredAmpScale)
                let maxLog = log(maxFilteredAmpScale)
                let logValue = minLog + (maxLog - minLog) * newValue
                filteredAmpScale = quantizeScale(exp(logValue))
                audio.filteredAmpScale = filteredAmpScale
            }
            .onChange(of: filterControlMode) { _, newMode in
                if newMode == .digital { syncFromAudioEngine() }
            }
            .onChange(of: triggerEnabled) { _, newValue in
                audio.triggerEnabled = newValue
                if !newValue { audio.resetTrigger() }
            }
            .onChange(of: triggerSourceMode) { _, newValue in
                audio.triggerSourceMode = newValue
            }
    }

    fileprivate func applyImporterModifiers<V: View>(to view: V) -> some View {
        view
            .fileImporter(
                isPresented: $showAudioImporter,
                allowedContentTypes: [.audio, .mp3, .wav, .mpeg4Audio, .aiff],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    startImportedAudioPlayback(url)
                case .failure(let error):
                    importedAudioErrorText = error.localizedDescription
                }
            }
            .onDisappear {
                importedAudioPlaybackTask?.cancel()
                importedAudioPlaybackTask = nil
                importedAudioPlaybackSessionID = UUID()
                audio.isExternalInputActive = false
            }
    }

    // MARK: - Sync Logic
    private func syncFromAudioEngine() {
        lowPassEnabled = true
        highPassEnabled = true

        // Sync Orders
        lowPassOrder = audio.lowPassOrder
        highPassOrder = audio.highPassOrder

        // Sync cutoff frequencies and recompute slider positions using fixed log mappings.
        let lpHz = audio.lowPassCutoffHz
        lowPassCutoffHz = lpHz
        lowPassSliderValue = lowPassSliderFromHz(lpHz)

        let hpHz = audio.highPassCutoffHz
        highPassCutoffHz = hpHz
        highPassSliderValue = highPassSliderFromHz(hpHz)

        // Sync Extra High Pass Sliders (for higher orders)
        for i in 0..<8 {
            if i < audio.highPassExtraCutoffs.count {
                let hz = audio.highPassExtraCutoffs[i]
                extraHighPassSliderValues[i] = Self.extraHpSliderFromHz(hz)
            }
        }
    }

    // MARK: - Header

    private var headerControls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(audio.isRunning ? "停止" : "开始") {
                    if audio.isRunning {
                        audio.stop()
                    } else {
                        audio.start()
                    }
                }
                .buttonStyle(audio.isRunning ? OscopeFlatButtonStyle(variant: .danger) : mainProminentControlButtonStyle)

                Button(audio.isWaveformPaused ? "继续" : "暂停") {
                    audio.toggleWaveformPaused()
                }
                .buttonStyle(mainControlButtonStyle)
                .disabled(!audio.isRunning)

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                        showRecordingPanel.toggle()
                    }
                } label: {
                    if audio.isRecording {
                        Text(audio.recordingDurationText)
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                    } else {
                        Text("录音")
                    }
                }
                .buttonStyle(audio.isRecording ? OscopeFlatButtonStyle(variant: .active) : mainControlButtonStyle)
                .disabled(!audio.isRunning)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: OscopeRecordButtonFrameKey.self,
                            value: geo.frame(in: .named("oscopeMainView"))
                        )
                    }
                )

                Button(audio.isMonitoring ? "关闭" : "监听") {
                    audio.toggleMonitoring()
                }
                .buttonStyle(audio.isMonitoring ? OscopeFlatButtonStyle(variant: .active) : mainControlButtonStyle)
                .disabled(!audio.isRunning)
            }

            Spacer(minLength: 12)

            Button("列表") {
                showRecordings = true
            }
            .buttonStyle(mainControlButtonStyle)
        }
    }

    // MARK: - Sections

    private var timeAndZoomSection: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showWaveformControls) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("时间窗口")
                            Spacer()
                            SmoothedValueText(windowMs) { value in
                                String(format: "%.0f ms", value)
                            }
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $timeSliderValue, in: 0...1)
                    }

                    HStack {
                        Text("Trigger")
                        Spacer()
                        Button {
                            triggerEnabled.toggle()
                        } label: {
                            EQStatusButtonLabel(title: triggerEnabled ? "已开启" : "已关闭", isOn: triggerEnabled)
                        }
                        .buttonStyle(mainControlButtonStyle)
                        .controlSize(.small)
                    }

                    Picker("Trigger触发信号", selection: $triggerSourceMode) {
                        ForEach(AudioEngineManager.TriggerSourceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("滤波前缩放")
                            Spacer()
                            Button("重置") {
                                ampScale = 1.0
                                let minLog = log(minAmpScale)
                                let maxLog = log(maxAmpScale)
                                let curLog = log(ampScale)
                                ampSliderValue = (curLog - minLog) / (maxLog - minLog)
                                audio.resetAmpScale()
                            }
                            .buttonStyle(mainControlButtonStyle)
                            .controlSize(.small)

                            SmoothedValueText(ampScale) { value in
                                String(format: "%.1fx", value)
                            }
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $ampSliderValue, in: 0...1)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("滤波后缩放")
                            Spacer()
                            Button("重置") {
                                filteredAmpScale = 1.0
                                let minLog = log(minFilteredAmpScale)
                                let maxLog = log(maxFilteredAmpScale)
                                let curLog = log(filteredAmpScale)
                                filteredAmpSliderValue = (curLog - minLog) / (maxLog - minLog)
                                audio.resetFilteredAmpScale()
                            }
                            .buttonStyle(mainControlButtonStyle)
                            .controlSize(.small)

                            SmoothedValueText(filteredAmpScale) { value in
                                String(format: "%.1fx", value)
                            }
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $filteredAmpSliderValue, in: 0...1)
                    }
                }
            } label: {
                HStack {
                    Text("波形显示设置")
                        .font(.headline)
                    Spacer()
                    if !showWaveformControls {
                        SmoothedValueText(windowMs) { value in
                            String(format: "%.0f ms", value)
                        }
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
    }

    private var filterSection: some View {
        GroupBox(label:
            HStack(spacing: 12) {
                Text("滤波器与增益设置")
                    .font(.headline)
                Spacer(minLength: 12)
                Picker("控制模式", selection: $filterControlMode) {
                    ForEach(FilterControlMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
        ) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Text("增益")
                    Slider(value: $audio.filteredGainSliderValue, in: 0...1)
                    let multiplier = audio.filteredGainMultiplier
                    VStack(alignment: .trailing, spacing: 2) {
                        SmoothedValueText(20.0 * log10(max(multiplier, 1e-6))) { value in
                            String(format: "%+.1f dB", value)
                        }
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        
                        SmoothedValueText(multiplier) { value in
                            formattedFilteredGainMultiplier(value)
                        }
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 48, alignment: .trailing)
                }

                Divider()

                if filterControlMode == .analog {
                    AnalogCircuitModeView(audio: audio)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        DisclosureGroup(isExpanded: $showLowPassControls) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Text("阶数")
                                        .font(.headline)
                                    Spacer(minLength: 0)
                                    SmoothedValueText(Double(lowPassOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minWidth: 64, alignment: .trailing)
                                    HStack(spacing: 4) {
                                        OscopeOrderStepButton(kind: .minus, action: {
                                            lowPassOrder = stepOrder(lowPassOrder, direction: -1)
                                            audio.lowPassOrder = lowPassOrder
                                        }, disabled: !canDecrease(lowPassOrder))
                                        OscopeOrderStepButton(kind: .plus, action: {
                                            lowPassOrder = stepOrder(lowPassOrder, direction: +1)
                                            audio.lowPassOrder = lowPassOrder
                                        }, disabled: !canIncrease(lowPassOrder))
                                    }
                                }

                                HStack {
                                    Text("截止频率")
                                    Spacer()
                                    SmoothedValueText(lowPassCutoffHz) { value in
                                        String(format: "%.0f Hz", quantizeLowPassCutoffHz(value))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $lowPassSliderValue, in: 0...1)
                                    .onChange(of: lowPassSliderValue) { _, newValue in
                                        lowPassCutoffHz = lowPassHzFromSlider(newValue)
                                    }

                                HStack {
                                    Text(String(format: "%.0f", minLowPassCutoff))
                                    Spacer()
                                    Text(String(format: "%.0f", maxLowPassCutoff))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, -6)

                                if lowPassOrder > 1 {
                                    ForEach(1..<lowPassOrder, id: \.self) { stageIndex in
                                        let arrayIndex = stageIndex - 1
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack {
                                                Text("第 \(stageIndex + 1) 级截止")
                                                Spacer()
                                                if arrayIndex < audio.lowPassExtraCutoffs.count {
                                                    Text(String(format: "%.0f Hz", audio.lowPassExtraCutoffs[arrayIndex]))
                                                        .font(.system(.body, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Slider(value: Binding(
                                                get: {
                                                    guard arrayIndex < extraLowPassSliderValues.count else { return 0 }
                                                    return extraLowPassSliderValues[arrayIndex]
                                                },
                                                set: { v in
                                                    if arrayIndex < extraLowPassSliderValues.count {
                                                        extraLowPassSliderValues[arrayIndex] = v
                                                        var hz = lowPassHzFromSlider(v)
                                                        hz = quantizeLowPassCutoffHz(hz)
                                                        if arrayIndex < audio.lowPassExtraCutoffs.count {
                                                            audio.lowPassExtraCutoffs[arrayIndex] = hz
                                                        }
                                                    }
                                                }
                                            ), in: 0...1)
                                            HStack {
                                                Text(String(format: "%.0f", minLowPassCutoff))
                                                Spacer()
                                                Text(String(format: "%.0f", maxLowPassCutoff))
                                            }
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.top, -6)
                                        }
                                        .padding(.top, 4)
                                    }
                                }

                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text("低通")
                                Spacer()
                                if !showLowPassControls {
                                    SmoothedValueText(lowPassCutoffHz) { value in
                                        String(format: "%.0fHz", quantizeLowPassCutoffHz(value))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                    SmoothedValueText(Double(lowPassOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        DisclosureGroup(isExpanded: $showHighPassControls) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Text("阶数")
                                        .font(.headline)
                                    Spacer(minLength: 0)
                                    SmoothedValueText(Double(highPassOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minWidth: 64, alignment: .trailing)
                                    HStack(spacing: 4) {
                                        OscopeOrderStepButton(kind: .minus, action: {
                                            highPassOrder = stepOrder(highPassOrder, direction: -1)
                                            audio.highPassOrder = highPassOrder
                                        }, disabled: !canDecrease(highPassOrder))
                                        OscopeOrderStepButton(kind: .plus, action: {
                                            highPassOrder = stepOrder(highPassOrder, direction: +1)
                                            audio.highPassOrder = highPassOrder
                                        }, disabled: !canIncrease(highPassOrder))
                                    }
                                }

                                HStack {
                                    Text("截止频率")
                                    Spacer()
                                    SmoothedValueText(highPassCutoffHz) { value in
                                        String(format: "%.0f Hz", quantizeHighPassCutoffHz(value))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $highPassSliderValue, in: 0...1)
                                    .onChange(of: highPassSliderValue) { _, newValue in
                                        highPassCutoffHz = highPassHzFromSlider(newValue)
                                    }

                                HStack {
                                    Text(String(format: "%.0f", minHighPassCutoff))
                                    Spacer()
                                    Text(String(format: "%.0f", maxHighPassCutoff))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, -6)

                                if highPassOrder > 1 {
                                    ForEach(1..<highPassOrder, id: \.self) { stageIndex in
                                        let arrayIndex = stageIndex - 1
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack {
                                                Text("第 \(stageIndex + 1) 级截止")
                                                Spacer()
                                                if arrayIndex < audio.highPassExtraCutoffs.count {
                                                    Text(String(format: "%.0f Hz", audio.highPassExtraCutoffs[arrayIndex]))
                                                        .font(.system(.body, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }

                                            Slider(value: Binding(
                                                get: {
                                                    guard arrayIndex < extraHighPassSliderValues.count else { return 0 }
                                                    return extraHighPassSliderValues[arrayIndex]
                                                },
                                                set: { v in
                                                    if arrayIndex < extraHighPassSliderValues.count {
                                                        extraHighPassSliderValues[arrayIndex] = v
                                                        var hz = Self.extraHpHzFromSlider(v)
                                                        hz = quantizeHighPassCutoffHz(hz)
                                                        if arrayIndex < audio.highPassExtraCutoffs.count {
                                                            audio.highPassExtraCutoffs[arrayIndex] = hz
                                                        }
                                                    }
                                                }
                                            ), in: 0...1)

                                            HStack {
                                                Text("30")
                                                Spacer()
                                                Text("1000")
                                            }
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.top, -6)
                                        }
                                        .padding(.top, 4)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text("高通")
                                Spacer()
                                if !showHighPassControls {
                                    SmoothedValueText(highPassCutoffHz) { value in
                                        String(format: "%.0fHz", quantizeHighPassCutoffHz(value))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                    SmoothedValueText(Double(highPassOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        DisclosureGroup(isExpanded: $showLowPassInverseControls) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Text("阶数")
                                        .font(.headline)
                                    Spacer(minLength: 0)
                                    SmoothedValueText(Double(lowPassInverseOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minWidth: 64, alignment: .trailing)
                                    HStack(spacing: 4) {
                                        OscopeOrderStepButton(kind: .minus, action: {
                                            lowPassInverseOrder = stepOrder(lowPassInverseOrder, direction: -1)
                                            audio.lowPassInverseOrder = lowPassInverseOrder
                                        }, disabled: !canDecrease(lowPassInverseOrder))
                                        OscopeOrderStepButton(kind: .plus, action: {
                                            lowPassInverseOrder = stepOrder(lowPassInverseOrder, direction: +1)
                                            audio.lowPassInverseOrder = lowPassInverseOrder
                                        }, disabled: !canIncrease(lowPassInverseOrder))
                                    }
                                }

                                HStack {
                                    Text("截止频率")
                                        .font(.callout)
                                    Spacer()
                                    SmoothedValueText(audio.lowPassInverseCutoffHz) { value in
                                        String(format: "%.0f Hz", quantizeLowPassInverseCutoffHz(value))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $lowPassInverseSliderValue, in: 0...1)
                                    .onChange(of: lowPassInverseSliderValue) { _, newValue in
                                        audio.lowPassInverseCutoffHz = lowPassInverseHzFromSlider(newValue)
                                    }

                                HStack {
                                    Text(String(format: "%.0f", minLowPassInverseCutoff))
                                    Spacer()
                                    Text(String(format: "%.0f", maxLowPassInverseCutoff))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, -6)

                                if lowPassInverseOrder > 1 {
                                    ForEach(1..<lowPassInverseOrder, id: \.self) { stageIndex in
                                        let arrayIndex = stageIndex - 1
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack {
                                                Text("第 \(stageIndex + 1) 级截止")
                                                Spacer()
                                                if arrayIndex < audio.lowPassInverseExtraCutoffs.count {
                                                    Text(String(format: "%.0f Hz", audio.lowPassInverseExtraCutoffs[arrayIndex]))
                                                        .font(.system(.body, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Slider(value: Binding(
                                                get: {
                                                    guard arrayIndex < extraLowPassInverseSliderValues.count else { return 0 }
                                                    return extraLowPassInverseSliderValues[arrayIndex]
                                                },
                                                set: { v in
                                                    if arrayIndex < extraLowPassInverseSliderValues.count {
                                                        extraLowPassInverseSliderValues[arrayIndex] = v
                                                        var hz = lowPassInverseHzFromSlider(v)
                                                        hz = quantizeLowPassInverseCutoffHz(hz)
                                                        if arrayIndex < audio.lowPassInverseExtraCutoffs.count {
                                                            audio.lowPassInverseExtraCutoffs[arrayIndex] = hz
                                                        }
                                                    }
                                                }
                                            ), in: 0...1)
                                            HStack {
                                                Text(String(format: "%.0f", minLowPassInverseCutoff))
                                                Spacer()
                                                Text(String(format: "%.0f", maxLowPassInverseCutoff))
                                            }
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.top, -6)
                                        }
                                        .padding(.top, 4)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.uturn.backward")
                                    .foregroundStyle(.secondary)
                                    .imageScale(.small)
                                Text("低通反向")
                                Spacer()
                                if !showLowPassInverseControls {
                                    SmoothedValueText(audio.lowPassInverseCutoffHz) { value in
                                        String(format: "%.0fHz", quantizeLowPassInverseCutoffHz(value))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                    SmoothedValueText(Double(lowPassInverseOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        DisclosureGroup(isExpanded: $showHighPassInverseControls) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Text("阶数")
                                        .font(.headline)
                                    Spacer(minLength: 0)
                                    SmoothedValueText(Double(highPassInverseOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minWidth: 64, alignment: .trailing)
                                    HStack(spacing: 4) {
                                        OscopeOrderStepButton(kind: .minus, action: {
                                            highPassInverseOrder = stepOrder(highPassInverseOrder, direction: -1)
                                            audio.highPassInverseOrder = highPassInverseOrder
                                        }, disabled: !canDecrease(highPassInverseOrder))
                                        OscopeOrderStepButton(kind: .plus, action: {
                                            highPassInverseOrder = stepOrder(highPassInverseOrder, direction: +1)
                                            audio.highPassInverseOrder = highPassInverseOrder
                                        }, disabled: !canIncrease(highPassInverseOrder))
                                    }
                                }

                                HStack {
                                    Text("截止频率")
                                        .font(.callout)
                                    Spacer()
                                    SmoothedValueText(audio.highPassInverseCutoffHz) { value in
                                        String(format: "%.0f Hz", quantizeHighPassInverseCutoffHz(value))
                                    }
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $highPassInverseSliderValue, in: 0...1)
                                    .onChange(of: highPassInverseSliderValue) { _, newValue in
                                        audio.highPassInverseCutoffHz = highPassInverseHzFromSlider(newValue)
                                    }

                                HStack {
                                    Text(String(format: "%.0f", minHighPassInverseCutoff))
                                    Spacer()
                                    Text(String(format: "%.0f", maxHighPassInverseCutoff))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, -6)

                                if highPassInverseOrder > 1 {
                                    ForEach(1..<highPassInverseOrder, id: \.self) { stageIndex in
                                        let arrayIndex = stageIndex - 1
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack {
                                                Text("第 \(stageIndex + 1) 级截止")
                                                Spacer()
                                                if arrayIndex < audio.highPassInverseExtraCutoffs.count {
                                                    Text(String(format: "%.0f Hz", audio.highPassInverseExtraCutoffs[arrayIndex]))
                                                        .font(.system(.body, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Slider(value: Binding(
                                                get: {
                                                    guard arrayIndex < extraHighPassInverseSliderValues.count else { return 0 }
                                                    return extraHighPassInverseSliderValues[arrayIndex]
                                                },
                                                set: { v in
                                                    if arrayIndex < extraHighPassInverseSliderValues.count {
                                                        extraHighPassInverseSliderValues[arrayIndex] = v
                                                        var hz = highPassInverseHzFromSlider(v)
                                                        hz = quantizeHighPassInverseCutoffHz(hz)
                                                        if arrayIndex < audio.highPassInverseExtraCutoffs.count {
                                                            audio.highPassInverseExtraCutoffs[arrayIndex] = hz
                                                        }
                                                    }
                                                }
                                            ), in: 0...1)
                                            HStack {
                                                Text(String(format: "%.0f", minHighPassInverseCutoff))
                                                Spacer()
                                                Text(String(format: "%.0f", maxHighPassInverseCutoff))
                                            }
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.top, -6)
                                        }
                                        .padding(.top, 4)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.uturn.backward")
                                    .foregroundStyle(.secondary)
                                    .imageScale(.small)
                                Text("高通反向")
                                Spacer()
                                if !showHighPassInverseControls {
                                    SmoothedValueText(audio.highPassInverseCutoffHz) { value in
                                        String(format: "%.0fHz", quantizeHighPassInverseCutoffHz(value))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                    SmoothedValueText(Double(highPassInverseOrder)) { value in
                                        String(format: "%d阶", Int(value.rounded()))
                                    }
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - EQ

    private var eqSection: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showEQControls) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Button {
                            audio.eqEnabled.toggle()
                        } label: {
                            EQStatusButtonLabel(title: "启用 EQ", isOn: audio.eqEnabled)
                        }
                        .buttonStyle(mainControlButtonStyle)

                        Button {
                            audio.eqIncludeFilterResponse.toggle()
                        } label: {
                            EQStatusButtonLabel(title: "滤波响应", isOn: audio.eqIncludeFilterResponse)
                        }
                        .buttonStyle(mainControlButtonStyle)

                        Spacer()

                        Button("重置") {
                            audio.eqBands = [
                                EQBand(type: .lowShelf, frequencyHz: 200, q: 0.3, gainDb: 0.0),
                                EQBand(type: .peaking, frequencyHz: 800, q: 0.6, gainDb: 0.0),
                                EQBand(type: .peaking, frequencyHz: 2000, q: 0.6, gainDb: 0.0),
                                EQBand(type: .highShelf, frequencyHz: 5000, q: 0.3, gainDb: 0.0)
                            ]
                        }
                        .buttonStyle(mainControlButtonStyle)
                        .controlSize(.small)
                    }

                    FrequencyResponseView(
                        frequenciesHz: audio.eqResponseFrequenciesHz,
                        eqMagnitudes: audio.eqResponseMagnitudes,
                        filterMagnitudes: audio.filterResponseMagnitudes,
                        totalMagnitudes: audio.totalResponseMagnitudes,
                        showsFilterReferenceCurves: audio.eqIncludeFilterResponse,
                        minDb: -40,
                        maxDb: 40
                    )
                    .opacity(audio.eqEnabled ? 1.0 : 0.55)

                    GroupBox("编辑选中段") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("选择段", selection: $selectedEQBandIndex) {
                                ForEach(audio.eqBands.indices, id: \.self) { i in
                                    Text("第 \(i + 1) 段").tag(i)
                                }
                            }
                            .pickerStyle(.segmented)
                            .padding(.bottom, 8)

                            eqBandEditor(index: selectedEQBandIndex)
                        }
                    }
                }
            } label: {
                Text("均衡器")
                    .font(.headline)
            }
        }
    }

    private func eqHzFromSlider(_ s: Double) -> Double {
        let s = min(max(s, 0.0), 1.0)
        let minF = 20.0
        let maxF = 20_000.0
        let minLog = log10(minF)
        let maxLog = log10(maxF)
        return pow(10.0, minLog + (maxLog - minLog) * s)
    }

    private func eqSliderFromHz(_ hz: Double) -> Double {
        let minF = 20.0
        let maxF = 20_000.0
        let f = min(max(hz, minF), maxF)
        let minLog = log10(minF)
        let maxLog = log10(maxF)
        return min(max((log10(f) - minLog) / (maxLog - minLog), 0.0), 1.0)
    }

    // MARK: - Order helpers

    private func snappedOrder(_ value: Int) -> Int {
        min(max(value, orderSteps.first ?? 0), orderSteps.last ?? 8)
    }

    private func stepOrder(_ current: Int, direction: Int) -> Int {
        let cur = snappedOrder(current)
        guard let idx = orderSteps.firstIndex(of: cur) else { return cur }
        let next = min(max(idx + direction, 0), orderSteps.count - 1)
        return orderSteps[next]
    }

    private func canDecrease(_ value: Int) -> Bool {
        snappedOrder(value) != orderSteps.first
    }

    private func canIncrease(_ value: Int) -> Bool {
        snappedOrder(value) != orderSteps.last
    }

    // MARK: - Quantization helpers

    private func roundUpOnlyWhenFracAtLeast08(_ x: Double) -> Double {
        let f = floor(x)
        let frac = x - f
        return (frac >= 0.8) ? (f + 1.0) : f
    }

    // MARK: - Scale quantization / steps

    private func scaleStep(for value: Double) -> Double {
        if value < 1.0 { return 0.05 }
        if value < 2.0 { return 0.10 }
        if value < 5.0 { return 0.20 }
        if value < 10.0 { return 0.50 }
        return 1.00
    }

    private func quantizeScale(_ value: Double) -> Double {
        let v = min(max(value, minAmpScale), maxAmpScale)
        if v >= maxAmpScale { return maxAmpScale }
        let step = scaleStep(for: v)
        let scaled = v / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        let q = qSteps * step
        return (q * 100).rounded() / 100
    }

    // MARK: - EQ Q display quantization

    private func qStep(for q: Double) -> Double {
        if q < 1.0 { return 0.01 }
        if q < 1.5 { return 0.02 }
        if q < 2.0 { return 0.05 }
        if q < 3.0 { return 0.10 }
        return 0.20
    }

    private func quantizeQForDisplay(_ q: Double) -> Double {
        let qq = max(0.0, q)
        let step = qStep(for: qq)
        let scaled = qq / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        let out = qSteps * step
        return (out * 100).rounded() / 100
    }

    // MARK: - Gain display

    private func filteredGainDisplayStep(for multiplier: Double) -> Double {
        if multiplier < 0.50 { return 0.02 }
		if multiplier < 2.00 { return 0.05 }
        if multiplier < 5.00 { return 0.10 }
        if multiplier < 10.0 { return 0.20 }
        if multiplier < 20.0 { return 0.50 }
        if multiplier < 40.0 { return 1.00 }
        if multiplier < 75.0 { return 2.00 }
        return 5.00
    }

    private func clampedFilteredGainMultiplier(_ multiplier: Double) -> Double {
        let value = max(filteredGainDisplayMinMultiplier, multiplier)
        let step = filteredGainDisplayStep(for: value)
        let scaled = value / step
        let snapped = roundUpOnlyWhenFracAtLeast08(scaled) * step
        let decimals: Double = value < 10.0 ? 100.0 : 1.0
        return (snapped * decimals).rounded() / decimals
    }

    private func formattedFilteredGainMultiplier(_ multiplier: Double) -> String {
        let clamped = clampedFilteredGainMultiplier(multiplier)
        let displayValue = min(clamped, 99.9)
        return displayValue < 10.0 ? String(format: "%.2fx", displayValue) : String(format: "%.1fx", displayValue)
    }

    private func lowPassWarp(_ t: Double) -> Double {
        let s = min(max(t, 0.0), 1.0)
        if s <= 0 { return 0 }
        if s >= 1 { return 1 }
        let gamma = 0.55
        var u = pow(s, gamma)
        func smoothstep01(_ x: Double) -> Double {
            let x = min(max(x, 0.0), 1.0)
            return x * x * (3.0 - 2.0 * x)
        }
        let top = smoothstep01((u - 0.65) / 0.35)
        u = u - 0.22 * top * u * (1.0 - u)
        return min(max(u, 0.0), 1.0)
    }

    // MARK: - High-pass slider mapping (logarithmic)

    private func highPassHzFromSlider(_ slider: Double) -> Double {
        let s = min(max(slider, 0.0), 1.0)
        let minLog10 = log10(minHighPassCutoff)
        let maxLog10 = log10(maxHighPassCutoff)
        let logValue = minLog10 + (maxLog10 - minLog10) * s
        return pow(10.0, logValue)
    }

    private func highPassSliderFromHz(_ hz: Double) -> Double {
        let hz = min(max(hz, minHighPassCutoff), maxHighPassCutoff)
        let minLog10 = log10(minHighPassCutoff)
        let maxLog10 = log10(maxHighPassCutoff)
        return min(max((log10(hz) - minLog10) / (maxLog10 - minLog10), 0.0), 1.0)
    }

    // MARK: - Low-pass slider mapping (logarithmic)

    private func lowPassHzFromSlider(_ slider: Double) -> Double {
        let s = min(max(slider, 0.0), 1.0)
        let minLog10 = log10(minLowPassCutoff)
        let maxLog10 = log10(maxLowPassCutoff)
        let logValue = minLog10 + (maxLog10 - minLog10) * s
        return pow(10.0, logValue)
    }

    private func lowPassSliderFromHz(_ hz: Double) -> Double {
        let hz = min(max(hz, minLowPassCutoff), maxLowPassCutoff)
        let minLog10 = log10(minLowPassCutoff)
        let maxLog10 = log10(maxLowPassCutoff)
        return min(max((log10(hz) - minLog10) / (maxLog10 - minLog10), 0.0), 1.0)
    }

    // MARK: - Inverse slider mappings

    private func highPassInverseHzFromSlider(_ slider: Double) -> Double {
        let s = min(max(slider, 0.0), 1.0)
        return pow(10.0, log10(minHighPassInverseCutoff) + (log10(maxHighPassInverseCutoff) - log10(minHighPassInverseCutoff)) * s)
    }

    private func highPassInverseSliderFromHz(_ hz: Double) -> Double {
        let hz = min(max(hz, minHighPassInverseCutoff), maxHighPassInverseCutoff)
        return min(max((log10(hz) - log10(minHighPassInverseCutoff)) / (log10(maxHighPassInverseCutoff) - log10(minHighPassInverseCutoff)), 0.0), 1.0)
    }

    private func lowPassInverseHzFromSlider(_ slider: Double) -> Double {
        let s = min(max(slider, 0.0), 1.0)
        return pow(10.0, log10(minLowPassInverseCutoff) + (log10(maxLowPassInverseCutoff) - log10(minLowPassInverseCutoff)) * s)
    }

    private func lowPassInverseSliderFromHz(_ hz: Double) -> Double {
        let hz = min(max(hz, minLowPassInverseCutoff), maxLowPassInverseCutoff)
        return min(max((log10(hz) - log10(minLowPassInverseCutoff)) / (log10(maxLowPassInverseCutoff) - log10(minLowPassInverseCutoff)), 0.0), 1.0)
    }

    private func lowPassUnwarp(_ u: Double) -> Double {
        let u = min(max(u, 0.0), 1.0)
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) * 0.5
            let um = lowPassWarp(mid)
            if um < u {
                lo = mid
            } else {
                hi = mid
            }
        }
        return (lo + hi) * 0.5
    }

    // MARK: - Cutoff quantization (七舍八入)

    private func quantizeLowPassCutoffHz(_ hz: Double) -> Double {
        let clamped = min(max(hz, minLowPassCutoff), maxLowPassCutoff)
        let step = cutoffStepLowPass(for: clamped)
        let scaled = clamped / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        return qSteps * step
    }

    private func cutoffStepLowPass(for hz: Double) -> Double {
        if hz < 1000 { return 50 }
        if hz < 2000 { return 100 }
        if hz < 10000 { return 200 }
        return 500
    }

    private func cutoffStepLowPassInverse(for hz: Double) -> Double {
        if hz < 500 { return 10 }
        if hz < 1000 { return 20 }
        if hz < 2000 { return 50 }
        if hz < 5000 { return 100 }
        if hz < 10000 { return 200 }
        return 500
    }

    private func cutoffStepHighPass(for hz: Double) -> Double {
        if hz < 100 { return 5 }
        if hz < 500 { return 10 }
        if hz < 1000 { return 20 }
        if hz < 2000 { return 50 }
        return 100
    }

    private func quantizeHighPassCutoffHz(_ hz: Double) -> Double {
        let clamped = min(max(hz, minHighPassCutoff), maxHighPassCutoff)
        let step = cutoffStepHighPass(for: clamped)
        let scaled = clamped / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        return qSteps * step
    }

    private func quantizeHighPassInverseCutoffHz(_ hz: Double) -> Double {
        let clamped = min(max(hz, minHighPassInverseCutoff), maxHighPassInverseCutoff)
        let step = cutoffStepHighPass(for: clamped)
        let scaled = clamped / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        return qSteps * step
    }

    private func quantizeLowPassInverseCutoffHz(_ hz: Double) -> Double {
        let clamped = min(max(hz, minLowPassInverseCutoff), maxLowPassInverseCutoff)
        let step = cutoffStepLowPassInverse(for: clamped)
        let scaled = clamped / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        return qSteps * step
    }

    // MARK: - EQ 编辑器

    private func eqBandEditor(index: Int) -> some View {
        let enabledBinding = Binding<Bool>(
            get: { audio.eqBands[index].enabled },
            set: { v in
                audio.eqBands[index].enabled = v
                audio.eqBands = audio.eqBands
                audio.notifyEQDidChange()
            }
        )
        let typeBinding = Binding<EQBandType>(
            get: { audio.eqBands[index].type },
            set: { v in
                audio.eqBands[index].type = v
                audio.eqBands = audio.eqBands
                audio.notifyEQDidChange()
            }
        )
        let freqBinding = Binding<Double>(
            get: { audio.eqBands[index].frequencyHz },
            set: { v in
                audio.eqBands[index].frequencyHz = oscopeEQ_QuantizeFrequencyHz(v)
                audio.eqBands = audio.eqBands
                audio.notifyEQDidChange()
            }
        )
        let gainBinding = Binding<Double>(
            get: { audio.eqBands[index].gainDb },
            set: { v in
                let snapped = (abs(v) < 0.2) ? 0.0 : v
                audio.eqBands[index].gainDb = snapped
                audio.eqBands = audio.eqBands
                audio.notifyEQDidChange()
            }
        )
        let qBinding = Binding<Double>(
            get: { audio.eqBands[index].q },
            set: { v in
                audio.eqBands[index].q = v
                audio.eqBands = audio.eqBands
                audio.notifyEQDidChange()
            }
        )
        let eqBand = audio.eqBands[index]
        let frequencySourceKey = AnyHashable("\(eqBand.id.uuidString)-frequency")
        let gainSourceKey = AnyHashable("\(eqBand.id.uuidString)-gain")
        let qSourceKey = AnyHashable("\(eqBand.id.uuidString)-q")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    enabledBinding.wrappedValue.toggle()
                } label: {
                    EQStatusButtonLabel(title: "启用此段", isOn: enabledBinding.wrappedValue)
                }
                .buttonStyle(mainControlButtonStyle)
                .layoutPriority(1)
                .frame(maxWidth: .infinity, alignment: .leading)

                Picker("类型", selection: typeBinding) {
                    ForEach(EQBandType.allCases) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            HStack {
                SmoothedValueText(freqBinding.wrappedValue, alpha: 0.55, sourceKey: frequencySourceKey) { value in
                    String(format: "%.0f Hz", value)
                }
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                SmoothedValueText(gainBinding.wrappedValue, alpha: 0.32, sourceKey: gainSourceKey) { value in
                    String(format: "%+.1f dB", value)
                }
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                SmoothedValueText(qBinding.wrappedValue, alpha: 0.32, sourceKey: qSourceKey) { value in
                    String(format: "Q %.2f", quantizeQForDisplay(value))
                }
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Slider(value: Binding(
                get: { eqSliderFromHz(freqBinding.wrappedValue) },
                set: { freqBinding.wrappedValue = oscopeEQ_QuantizeFrequencyHz(eqHzFromSlider($0)) }
            ), in: 0...1)

            GeometryReader { geo in
                let total = max(geo.size.width, 1)
                let spacing: CGFloat = 10
                let gainW = (total - spacing) * 3.0 / 5.0
                let qW = (total - spacing) * 2.0 / 5.0

                HStack(spacing: spacing) {
                    Slider(
                        value: Binding(
                            get: { oscopeEQ_GainSliderFromDb(gainBinding.wrappedValue) },
                            set: { gainBinding.wrappedValue = oscopeEQ_GainDbFromSlider($0) }
                        ),
                        in: 0...1
                    )
                    .frame(width: gainW)

                    Slider(
                        value: Binding(
                            get: { oscopeEQ_QSliderFromValue(qBinding.wrappedValue) },
                            set: { qBinding.wrappedValue = oscopeEQ_QValueFromSlider($0) }
                        ),
                        in: 0...1
                    )
                    .frame(width: qW)
                }
            }
            .frame(height: 30)
        }
    }

    private func startImportedAudioPlayback(_ url: URL) {
        let sessionID = UUID()
        importedAudioPlaybackSessionID = sessionID

        importedAudioPlaybackTask?.cancel()
        importedAudioPlaybackTask = nil
        audio.isExternalInputActive = false

        let hasSecurityAccess = url.startAccessingSecurityScopedResource()

        importedAudioURL = url
        importedAudioName = url.lastPathComponent
        importedAudioPositionSeconds = 0
        importedAudioDurationSeconds = 0
        importedAudioErrorText = nil
        isImportedAudioPlaying = false

        importedAudioPlaybackTask = Task {
            defer {
                if hasSecurityAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            @Sendable func isCurrentSession() async -> Bool {
                await MainActor.run { importedAudioPlaybackSessionID == sessionID }
            }

            do {
                let source = try AudioFileInputSource(url: url, outputSampleRate: audio.sampleRate)
                try source.start()

                guard await isCurrentSession(), !Task.isCancelled else {
                    source.stop()
                    return
                }

                await MainActor.run {
                    guard importedAudioPlaybackSessionID == sessionID else { return }
                    importedAudioDurationSeconds = source.totalDurationSeconds
                    isImportedAudioPlaying = true
                    audio.isExternalInputActive = true
                }

                while !Task.isCancelled, let chunk = source.pullMonoSamples(maxFrames: 1024) {
                    guard await isCurrentSession() else {
                        source.stop()
                        return
                    }

                    if chunk.isEmpty {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        continue
                    }

                    while !audio.isReadyForExternalSamples(frameCount: chunk.count) && !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }

                    guard await isCurrentSession(), !Task.isCancelled else {
                        source.stop()
                        return
                    }

                    audio.feedExternalSamples(chunk)

                    let state = source.playbackState
                    await MainActor.run {
                        guard importedAudioPlaybackSessionID == sessionID else { return }
                        importedAudioPositionSeconds = state.positionSeconds
                        importedAudioDurationSeconds = state.durationSeconds
                        isImportedAudioPlaying = state.isPlaying
                    }
                }

                source.stop()
                await MainActor.run {
                    guard importedAudioPlaybackSessionID == sessionID else { return }
                    importedAudioPositionSeconds = importedAudioDurationSeconds
                    isImportedAudioPlaying = false
                    audio.isExternalInputActive = false
                }
            } catch {
                await MainActor.run {
                    guard importedAudioPlaybackSessionID == sessionID else { return }
                    importedAudioErrorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    isImportedAudioPlaying = false
                    audio.isExternalInputActive = false
                }
            }
        }
    }

    // ...existing code...
}

private struct EQStatusButtonLabel: View {
    let title: String
    let isOn: Bool

    private var outerGlowColor: Color {
        isOn ? Color(red: 0.10, green: 0.28, blue: 0.72).opacity(0.24) : .clear
    }

    private var middleGlowColor: Color {
        isOn ? Color(red: 0.08, green: 0.32, blue: 0.82).opacity(0.68) : Color.black.opacity(0.10)
    }

    private var coreColor: Color {
        isOn ? Color(red: 0.34, green: 0.60, blue: 0.96) : Color.secondary.opacity(0.72)
    }

    private var highlightColor: Color {
        isOn ? Color.white.opacity(0.96) : Color.white.opacity(0.16)
    }

    private var ringColor: Color {
        isOn ? Color.white.opacity(0.40) : Color.primary.opacity(0.08)
    }

    private var shadowColor: Color {
        isOn ? Color(red: 0.08, green: 0.26, blue: 0.78).opacity(0.84) : Color.black.opacity(0.10)
    }

    private var secondaryShadowColor: Color {
        isOn ? Color(red: 0.10, green: 0.28, blue: 0.72).opacity(0.34) : .clear
    }

    private var highlightShadowColor: Color {
        isOn ? Color.white.opacity(0.32) : .clear
    }

    private var lampView: some View {
        ZStack {
            Circle()
                .fill(outerGlowColor)
                .frame(width: 15, height: 15)
                .blur(radius: isOn ? 3.3 : 0)

            Circle()
                .fill(middleGlowColor)
                .frame(width: 10, height: 10)
                .blur(radius: isOn ? 0.85 : 0)

            Circle()
                .fill(coreColor)
                .frame(width: 8, height: 8)
                .overlay(
                    Circle()
                        .fill(highlightColor)
                        .frame(width: 3, height: 3)
                        .offset(x: -1.4, y: -1.6)
                )
                .overlay(
                    Circle()
                        .stroke(ringColor, lineWidth: 0.45)
                )
                .shadow(color: shadowColor, radius: isOn ? 6.5 : 1.2, x: 0, y: 0)
                .shadow(color: secondaryShadowColor, radius: 2.2, x: 0, y: 0)
                .shadow(color: highlightShadowColor, radius: 1.2, x: 0, y: 0)
        }
        .frame(width: 15, height: 15)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            lampView
        }
    }
}

private struct OscopeFlatButtonStyle: ButtonStyle {
    enum Variant {
        case normal
        case active
        case danger
    }

    var variant: Variant = .normal
    var isTabular: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let baseFont = Font.system(.body, design: .default).weight(fontWeight)
        configuration.label
            .font(isTabular ? baseFont.monospacedDigit() : baseFont)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(borderColor(isPressed: configuration.isPressed), lineWidth: 0.8)
            )
            .foregroundStyle(foregroundColor)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var fontWeight: Font.Weight {
        switch variant {
        case .normal:
            return .medium
        case .active, .danger:
            return .semibold
        }
    }

    private var foregroundColor: Color {
        switch variant {
        case .normal:
            return .primary
        case .active, .danger:
            return .white
        }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        switch variant {
        case .normal:
            return Color(uiColor: .secondarySystemFill).opacity(isPressed ? 0.95 : 0.78)
        case .active:
            return Color.blue.opacity(isPressed ? 0.74 : 0.84)
        case .danger:
            return Color.red.opacity(isPressed ? 0.76 : 0.88)
        }
    }

    private func borderColor(isPressed: Bool) -> Color {
        switch variant {
        case .normal:
            return Color.primary.opacity(isPressed ? 0.12 : 0.08)
        case .active:
            return Color.blue.opacity(isPressed ? 0.88 : 0.96)
        case .danger:
            return Color.red.opacity(isPressed ? 0.9 : 0.98)
        }
    }
}

private struct OscopeOrderStepButton: View {
    enum Kind { case minus, plus }

    let kind: Kind
    let action: () -> Void
    var disabled: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: kind == .minus ? "minus" : "plus")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(OscopeFlatButtonStyle())
        .controlSize(.small)
        .disabled(disabled)
    }
}

private struct RecordingPopover: View {
    @ObservedObject var audio: AudioEngineManager
    @Binding var isPresented: Bool

    var body: some View {
        VStack(spacing: 10) {
            Text(audio.recordingDurationCentisecondText)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(audio.isRecording && !audio.isRecordingPaused ? .red : .primary)

            RecordingMeterView(samples: audio.recordingMeterWaveform)
                .frame(width: 170, height: 56)

            HStack(spacing: 10) {
                Button(audio.isRecording ? "停止" : "开始") {
                    audio.toggleRecording()
                }
                .buttonStyle(audio.isRecording ? OscopeFlatButtonStyle(variant: .danger) : OscopeFlatButtonStyle(variant: .active))
                .disabled(!audio.isRunning)

                Button(audio.isRecordingPaused ? "继续" : "暂停") {
                    audio.toggleRecordingPause()
                }
                .buttonStyle(OscopeFlatButtonStyle())
                .disabled(!audio.isRecording)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .bottom) {
            TrianglePointer()
                .fill(Color(uiColor: .secondarySystemBackground))
                .frame(width: 18, height: 10)
                .offset(y: 9)
        }
        .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 8)
    }
}

private struct RecordingMeterView: View {
    let samples: [Float]

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let midY = size.height / 2
            let centerX = size.width / 2
            let drawableWidth = max(centerX - 6, 1)
            let history = Array(samples.suffix(60))
            let peak = history.max() ?? 0
            let adaptivePeak = max(peak, 0.05)

            Canvas { context, size in
                let guideRect = CGRect(x: 0, y: 0, width: centerX, height: size.height)
                context.fill(
                    Path(roundedRect: guideRect, cornerRadius: 10),
                    with: .color(Color.red.opacity(0.03))
                )

                var midline = Path()
                midline.move(to: CGPoint(x: 0, y: midY))
                midline.addLine(to: CGPoint(x: centerX - 8, y: midY))
                context.stroke(midline, with: .color(.secondary.opacity(0.18)), lineWidth: 1)

                var centerLine = Path()
                centerLine.move(to: CGPoint(x: centerX, y: 4))
                centerLine.addLine(to: CGPoint(x: centerX, y: size.height - 4))
                context.stroke(centerLine, with: .color(.red.opacity(0.95)), lineWidth: 1.5)

                guard !history.isEmpty else { return }
                let barSpacing = drawableWidth / CGFloat(max(history.count, 1))
                let barWidth = max(2, min(4, barSpacing * 0.56))

                for (index, sample) in history.enumerated() {
                    let normalized = CGFloat(min(max(sample / adaptivePeak, 0), 1))
                    let halfHeight = max(1.5, normalized * (size.height * 0.46))
                    let x = centerX - CGFloat(history.count - index) * barSpacing + (barSpacing - barWidth) / 2
                    let rect = CGRect(x: x, y: midY - halfHeight, width: barWidth, height: halfHeight * 2)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                        with: .color(.red.opacity(0.92))
                    )
                }
            }
        }
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.secondary.opacity(0.12), lineWidth: 0.8)
        )
    }
}

private struct TrianglePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

private extension Float {
    func clamped(to range: ClosedRange<Float>) -> Float {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

#Preview {
    NavigationStack {
        OscopeMainView()
    }
}

private struct OscopeMainViewEventModifiers: ViewModifier {
    let view: OscopeMainView

    func body(content: Content) -> some View {
        view.applyEventModifiers(to: content)
    }
}

// MARK: - 增益范围设置

fileprivate struct GainSettingsView: View {
    @ObservedObject var audio: AudioEngineManager
    @Environment(\.dismiss) private var dismiss

    @State private var minDb: Double
    @State private var maxDb: Double

    init(audio: AudioEngineManager) {
        self.audio = audio
        _minDb = State(initialValue: 20.0 * log10(audio.filteredGainMinMultiplier))
        _maxDb = State(initialValue: 20.0 * log10(audio.filteredGainMaxMultiplier))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("增益范围设置")
                    .font(.headline)
                Spacer()
                Button("恢复默认") {
                    minDb = -16.0
                    maxDb = 32.0
                }
                .font(.callout)
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("完成") {
                    apply()
                    dismiss()
                }
                .font(.callout)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            GroupBox {
                VStack(spacing: 12) {
                    VStack(spacing: 4) {
                        HStack {
                            Text("最小增益")
                            Spacer()
                            Text(String(format: "%.1f dB (%.3fx)", minDb, dBToMultiplier(minDb)))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $minDb, in: -60...(-3), step: 1.0)
                    }

                    VStack(spacing: 4) {
                        HStack {
                            Text("最大增益")
                            Spacer()
                            Text(String(format: "%.1f dB (%.1fx)", maxDb, dBToMultiplier(maxDb)))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $maxDb, in: 10...60, step: 1.0)
                    }
                }
            }
        }
        .padding()
    }

    private func apply() {
        let minM = dBToMultiplier(minDb)
        let maxM = dBToMultiplier(maxDb)
        if minM < maxM {
            audio.filteredGainMinMultiplier = minM
            audio.filteredGainMaxMultiplier = maxM
        }
    }

    private func dBToMultiplier(_ db: Double) -> Double {
        pow(10.0, db / 20.0)
    }
}
