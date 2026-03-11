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

    @State private var windowMs: Double = 20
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

    @State private var lowPassCutoffHz: Double = 18000
    @State private var highPassCutoffHz: Double = 100

    @State private var lowPassSliderValue: Double = 0.0
    @State private var highPassSliderValue: Double = 0.0

    private let minLowPassCutoff: Double = 800
    private let maxLowPassCutoff: Double = 30000

    private let minHighPassCutoff: Double = 30
    private let maxHighPassCutoff: Double = 8000

    @StateObject private var audio = AudioEngineManager()

    @State private var showRecordings: Bool = false
    @State private var showRecordingPanel: Bool = false
    @State private var recordingButtonFrame: CGRect = .zero
    @State private var filteredSampleConsumerID: UUID?
    @State private var videoPermissionDeniedAlert = false
    @State private var isClosingVideoRecorder = false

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

    // 新增：波形显示设置展开状态
    @State private var showWaveformControls: Bool = false

    // Waveform Gesture State
    @State private var dragStartTimeSlider: Double?
    @State private var dragStartAmpSlider: Double?
    @State private var dragStartFilteredAmpSlider: Double?
    // Split locking state to avoid conflicts
    @State private var rawDragLockedAxis: Axis?
    @State private var filteredDragLockedAxis: Axis?

    // 新增：均衡器展开状态（默认折叠）
    @State private var showEQControls: Bool = false

    // 新增：原始波形高度（用于动态调整波形视图高度）
    @State private var rawWaveformHeight: Double = 70
    @State private var filteredWaveformHeight: Double = 120

    // Extra high-pass slider states (30Hz - 1000Hz)
    @State private var extraHighPassSliderValues: [Double] = Array(repeating: 0.0, count: 8)

    // Extra high-pass mapping
    private static let extraHpMin: Double = 30
    private static let extraHpMax: Double = 1000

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

        // Initialize extra HP slider values
        // Default to highPassCutoffHz if within range (20-1000), otherwise use audio default or clamped
        let defaultExtraHz = min(max(highPassCutoffHz, Self.extraHpMin), Self.extraHpMax)

        var extraVals = [Double]()
        for _ in 0..<8 {
            extraVals.append(Self.extraHpSliderFromHz(defaultExtraHz))
        }
        _extraHighPassSliderValues = State(initialValue: extraVals)

        // Remove unused lpMinLog10/lpMaxLog10/lpCurLog10 since low-pass slider init uses lowPassSliderFromHz.
        // (Deleted the temporary pure-log init variables.)
    }

    var body: some View {
        VStack(spacing: 12) {
            // 顶部自定义标题（比导航栏更贴顶，也更省空间）
            HStack {
                Text("WaveStudio v0.8.1")
                    .font(.title3.weight(.semibold).monospaced())
                Spacer()

                // 输出路由选择（AirPods/扬声器/其他）
                AudioRoutePicker()
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("选择输出设备")
            }

            // 当前输入输出路由（调试/确认用）
            if showsTopDebugInfo && !audio.audioRouteDebugText.isEmpty {
                Text(audio.audioRouteDebugText)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // 固定在顶部的两条波形
            VStack(spacing: 4) {
                HStack {
                    (Text("滤波前波形 (缩放: ") +
                     Text(String(format: "%.1fx", ampScale)).font(.system(.headline, design: .monospaced)) +
                     Text(")"))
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
                            // If axis not locked, determine it
                            if rawDragLockedAxis == nil {
                                if abs(g.translation.width) > abs(g.translation.height) {
                                    rawDragLockedAxis = .horizontal
                                } else if abs(g.translation.height) > abs(g.translation.width) {
                                    rawDragLockedAxis = .vertical
                                }
                            }

                            // Horizontal Drag -> Window Time (Synched)
                            if rawDragLockedAxis == .horizontal {
                                if dragStartTimeSlider == nil { dragStartTimeSlider = timeSliderValue }
                                if let start = dragStartTimeSlider {
                                    // Sensitivity: increased divisor for finer control
                                    let delta = g.translation.width / 1000.0
                                    timeSliderValue = min(max(start + delta, 0.0), 1.0)
                                }
                            }

                            // Vertical Drag -> Amp Scale (Pre-filter)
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
                    (Text("滤波后波形 (缩放: ") +
                     Text(String(format: "%.1fx", filteredAmpScale)).font(.system(.headline, design: .monospaced)) +
                     Text(")"))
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
                            // If axis not locked, determine it
                            if filteredDragLockedAxis == nil {
                                if abs(g.translation.width) > abs(g.translation.height) {
                                    filteredDragLockedAxis = .horizontal
                                } else if abs(g.translation.height) > abs(g.translation.width) {
                                    filteredDragLockedAxis = .vertical
                                }
                            }

                            // Horizontal Drag -> Window Time (Synched)
                            if filteredDragLockedAxis == .horizontal {
                                if dragStartTimeSlider == nil { dragStartTimeSlider = timeSliderValue }
                                if let start = dragStartTimeSlider {
                                    let delta = g.translation.width / 1000.0
                                    timeSliderValue = min(max(start + delta, 0.0), 1.0)
                                }
                            }

                            // Vertical Drag -> Filtered Amp Scale (Post-filter)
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

            // 下方设置区可滚动，后续均衡器直接往里面加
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
        .onAppear {
            audio.windowMs = windowMs
            audio.ampScale = ampScale
            audio.filteredAmpScale = filteredAmpScale
            audio.filteredGainSliderValue = 0.0

            // Wire filter UI defaults into audio on first appear
            audio.lowPassEnabled = lowPassEnabled
            audio.highPassEnabled = highPassEnabled
            audio.lowPassOrder = lowPassOrder
            audio.highPassOrder = highPassOrder
            audio.lowPassCutoffHz = lowPassCutoffHz
            audio.highPassCutoffHz = highPassCutoffHz

            // Sync extra cutoffs from local state to audio engine
            for i in 0..<8 {
                if i < extraHighPassSliderValues.count, i < audio.highPassExtraCutoffs.count {
                    let hz = Self.extraHpHzFromSlider(extraHighPassSliderValues[i])
                    audio.highPassExtraCutoffs[i] = (hz * 10).rounded() / 10
                }
            }

            audio.reloadRecordingsFromDisk()
        }
        // Keep engine parameters in sync with UI changes
        .onChange(of: lowPassEnabled) { _, v in audio.lowPassEnabled = v }
        .onChange(of: highPassEnabled) { _, v in audio.highPassEnabled = v }
        .onChange(of: lowPassOrder) { _, v in audio.lowPassOrder = v }
        .onChange(of: highPassOrder) { oldOrder, newOrder in
            audio.highPassOrder = newOrder

            // When increasing order, sync newly revealed extra stages to main cutoff
            if newOrder > oldOrder {
                let currentHz = highPassCutoffHz
                // Clamp main Hz to the extra slider range (20-1000)
                var targetHz = min(max(currentHz, Self.extraHpMin), Self.extraHpMax)

                // Quantize to match display rules (so it snaps to 550 instead of 554, etc.)
                targetHz = quantizeHighPassCutoffHz(targetHz)

                let targetSliderVal = Self.extraHpSliderFromHz(targetHz)

                // Extra parameters use indices starting from 0 (for 2nd stage)
                // Order 1 -> uses 0 extras. Order 2 -> uses 1 extra (index 0).
                let startIdx = max(0, oldOrder - 1)
                let endIdx = max(0, newOrder - 1)

                for i in startIdx..<endIdx {
                    if i < extraHighPassSliderValues.count {
                        extraHighPassSliderValues[i] = targetSliderVal
                        // Update audio engine immediately
                        if i < audio.highPassExtraCutoffs.count {
                            audio.highPassExtraCutoffs[i] = (targetHz * 10).rounded() / 10
                        }
                    }
                }
            }
        }
        .onChange(of: lowPassCutoffHz) { _, v in audio.lowPassCutoffHz = v }
        .onChange(of: highPassCutoffHz) { _, v in audio.highPassCutoffHz = v }
        // Move waveform slider logic here to ensure it runs even when DisclosureGroup is collapsed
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
            if newMode == .digital {
                syncFromAudioEngine()
            }
        }
    }

    // MARK: - Sync Logic

    private func syncFromAudioEngine() {
        // Sync Enabled States
        lowPassEnabled = audio.lowPassEnabled
        highPassEnabled = audio.highPassEnabled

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
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Button(audio.isRunning ? "停止" : "开始") {
                        if audio.isRunning {
                            audio.stop()
                        } else {
                            audio.start()
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Button(audio.isWaveformPaused ? "继续" : "暂停") {
                        audio.toggleWaveformPaused()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!audio.isRunning)

                    Button(audio.isRecording ? audio.recordingDurationText : "录音") {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                            showRecordingPanel.toggle()
                        }
                    }
                    .buttonStyle(.bordered)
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
                    .buttonStyle(.bordered)
                    .disabled(!audio.isRunning)

                    Button(audio.isTestSignalOn ? "停止测试" : "测试") {
                        audio.toggleTestSignal()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }

            Spacer(minLength: 8)

            Button("录音列表") {
                showRecordings = true
            }
            .buttonStyle(.bordered)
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
                            Text(String(format: "%.0f ms", windowMs))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $timeSliderValue, in: 0...1)
                    }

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
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Text(String(format: "%.1fx", ampScale))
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
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Text(String(format: "%.1fx", filteredAmpScale))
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
                        Text(String(format: "%.0f ms", windowMs))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
    }

    private var filterSection: some View {
        GroupBox("滤波器与增益设置") {
            VStack(spacing: 12) {
                // 1. 模式选择器
                Picker("控制模式", selection: $filterControlMode) {
                    ForEach(FilterControlMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                // 2. 增益（原“滤波后增益”）
                HStack(spacing: 12) {
                    Text("增益")
                    Slider(value: $audio.filteredGainSliderValue, in: 0...1)
                    let multiplier = audio.filteredGainMultiplier
                    Text(formattedFilteredGainMultiplier(multiplier))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 48, alignment: .trailing)
                }

                Divider()

                // 3. 滤波器控制内容
                if filterControlMode == .analog {
                    AnalogCircuitModeView(audio: audio)
                } else {
                    // 数字控制区
                    VStack(alignment: .leading, spacing: 10) {
                        // 低通（可折叠）
                        DisclosureGroup(isExpanded: $showLowPassControls) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Toggle("是否启用", isOn: $lowPassEnabled)
                                    Spacer(minLength: 0)
                                    Text(String(format: "%d阶", lowPassOrder))
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minWidth: 64, alignment: .trailing)
                                    HStack(spacing: 4) {
                                        OscopeOrderStepButton(kind: .minus, action: {
                                            lowPassOrder = stepOrder(lowPassOrder, direction: -1)
                                        }, disabled: !canDecrease(lowPassOrder))
                                        OscopeOrderStepButton(kind: .plus, action: {
                                            lowPassOrder = stepOrder(lowPassOrder, direction: +1)
                                        }, disabled: !canIncrease(lowPassOrder))
                                    }
                                }

                                HStack {
                                    Text("截止")

                                    Spacer()

                                    Text(String(format: "%.0f Hz", quantizeLowPassCutoffHz(lowPassCutoffHz)))
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $lowPassSliderValue, in: 0...1)
                                    .onChange(of: lowPassSliderValue) { _, newValue in
                                        // Use continuous value (unquantized) for actual processing
                                        lowPassCutoffHz = lowPassHzFromSlider(newValue)
                                    }
                                    .disabled(!lowPassEnabled)

                                HStack {
                                    Text(String(format: "%.0f", minLowPassCutoff))
                                    Spacer()
                                    Text(String(format: "%.0f", maxLowPassCutoff))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, -6)
                            }
                        } label: {
                            HStack {
                                Text("低通")
                                Spacer()
                                if !showLowPassControls {
                                    Text(String(format: "%.0fHz  %d阶  %@", quantizeLowPassCutoffHz(lowPassCutoffHz), lowPassOrder, lowPassEnabled ? "已启用" : "未启用"))
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(lowPassEnabled ? .primary : .secondary)
                                }
                            }
                        }

                        Divider()
                            .padding(.vertical, 2)

                        // 高通（可折叠）
                        DisclosureGroup(isExpanded: $showHighPassControls) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Toggle("是否启用", isOn: $highPassEnabled)
                                    Spacer(minLength: 0)
                                    Text(String(format: "%d阶", highPassOrder))
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minWidth: 64, alignment: .trailing)
                                    HStack(spacing: 4) {
                                        OscopeOrderStepButton(kind: .minus, action: {
                                            highPassOrder = stepOrder(highPassOrder, direction: -1)
                                        }, disabled: !canDecrease(highPassOrder))
                                        OscopeOrderStepButton(kind: .plus, action: {
                                            highPassOrder = stepOrder(highPassOrder, direction: +1)
                                        }, disabled: !canIncrease(highPassOrder))
                                    }
                                }

                                HStack {
                                    Text("截止")

                                    Spacer()

                                    Text(String(format: "%.0f Hz", quantizeHighPassCutoffHz(highPassCutoffHz)))
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Slider(value: $highPassSliderValue, in: 0...1)
                                    .onChange(of: highPassSliderValue) { _, newValue in
                                        // Use continuous value (unquantized) for actual processing
                                        highPassCutoffHz = highPassHzFromSlider(newValue)
                                    }
                                    .disabled(!highPassEnabled)

                                HStack {
                                    Text(String(format: "%.0f", minHighPassCutoff))
                                    Spacer()
                                    Text(String(format: "%.0f", maxHighPassCutoff))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, -6)

                                // Additional stages sliders (if order > 1)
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
                                                        // Sync to audio engine
                                                        var hz = Self.extraHpHzFromSlider(v)

                                                        // Quantize using the same rule as the main high-pass filter
                                                        hz = quantizeHighPassCutoffHz(hz)

                                                        // Ensure array is large enough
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
                            HStack {
                                Text("高通")
                                Spacer()
                                if !showHighPassControls {
                                    Text(String(format: "%.0fHz  %d阶  %@", quantizeHighPassCutoffHz(highPassCutoffHz), highPassOrder, highPassEnabled ? "已启用" : "未启用"))
                                        .font(.system(.callout, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(highPassEnabled ? .primary : .secondary)
                                }
                            }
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
                        Toggle("启用 EQ", isOn: $audio.eqEnabled)
                        Spacer()
                        Button("重置") {
                            audio.eqBands = [
                                EQBand(type: .lowShelf, frequencyHz: 200, q: 0.3, gainDb: 0.0),
                                EQBand(type: .peaking, frequencyHz: 800, q: 0.6, gainDb: 0.0),
                                EQBand(type: .peaking, frequencyHz: 2000, q: 0.6, gainDb: 0.0),
                                EQBand(type: .highShelf, frequencyHz: 5000, q: 0.3, gainDb: 0.0)
                            ]
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    FrequencyResponseView(
                        frequenciesHz: audio.eqResponseFrequenciesHz,
                        magnitudes: audio.eqResponseMagnitudes,
                        minDb: -32,
                        maxDb: 32
                    )
                    .opacity(audio.eqEnabled ? 1.0 : 0.55)

                    // ✅ 只保留新版（选择段 + 编辑选中段），旧版 ForEach 每段一块的 UI 已移除。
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

    /// 七舍八入：小数部分 >= 0.8 才进位，否则舍去。
    private func roundUpOnlyWhenFracAtLeast08(_ x: Double) -> Double {
        let f = floor(x)
        let frac = x - f
        return (frac >= 0.8) ? (f + 1.0) : f
    }

    // MARK: - Scale quantization / steps

    private func scaleStep(for value: Double) -> Double {
        // 规则：0.3-2倍：0.01；2-3倍：0.02；3-5倍：0.05；5倍以上：0.10
        if value < 1.0 { return 0.05 }
        if value < 2.0 { return 0.10 }
        if value < 5.0 { return 0.20 }
        if value < 10.0 { return 0.50 }
        return 1.00
    }

    private func quantizeScale(_ value: Double) -> Double {
        // Clamp first
        let v = min(max(value, minAmpScale), maxAmpScale)

        // Allow hitting the hard upper bound exactly.
        if v >= maxAmpScale { return maxAmpScale }

        let step = scaleStep(for: v)
        let scaled = v / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        let q = qSteps * step
        // 始终显示两位小数
        return (q * 100).rounded() / 100
    }

    // MARK: - EQ Q display quantization

    private func qStep(for q: Double) -> Double {
        // 显示规则：
        // <1      -> 0.01
        // 1–1.5   -> 0.02
        // 1.5–2   -> 0.05
        // 2–3     -> 0.10
        // >=3     -> 0.20
        if q < 1.0 { return 0.01 }
        if q < 1.5 { return 0.02 }
        if q < 2.0 { return 0.05 }
        if q < 3.0 { return 0.10 }
        return 0.20
    }

    private func quantizeQForDisplay(_ q: Double) -> Double {
        // 只用于显示，不改变实际滤波参数（实际仍用连续 q）
        let qq = max(0.0, q)
        let step = qStep(for: qq)
        let scaled = qq / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        let out = qSteps * step
        // 避免浮点显示噪声：固定到 2 位小数即可满足最小步进 0.01
        return (out * 100).rounded() / 100
    }

    // MARK: - Gain display

    private func filteredGainDisplayStep(for multiplier: Double) -> Double {
        if multiplier < 5.0 { return 0.1 }
        if multiplier < 10.0 { return 0.2 }
        if multiplier < 20.0 { return 0.5 }
        if multiplier < 50.0 { return 1.0 }
        if multiplier < 75.0 { return 2.0 }
        return 5.0
    }

    private func clampedFilteredGainMultiplier(_ multiplier: Double) -> Double {
        let value = max(1.0, multiplier)
        let step = filteredGainDisplayStep(for: value)
        let scaled = value / step
        let snapped = roundUpOnlyWhenFracAtLeast08(scaled) * step
        let decimals: Double = step < 1.0 ? 10.0 : 1.0
        return (snapped * decimals).rounded() / decimals
    }

    private func formattedFilteredGainMultiplier(_ multiplier: Double) -> String {
        let clamped = clampedFilteredGainMultiplier(multiplier)
        return String(format: "%.1fx", clamped)
    }

    private func lowPassWarp(_ t: Double) -> Double {
        // Log-domain travel re-allocation.
        // - Midpoint shifted upward (less travel spent on 2k–6k)
        // - 10k–30k gets finer control
        let s = min(max(t, 0.0), 1.0)
        if s <= 0 { return 0 }
        if s >= 1 { return 1 }

        // Base curve: u = s^gamma (gamma < 1 pushes midpoint up)
        let gamma = 0.55
        var u = pow(s, gamma)

        // Extra high-end fine control: gently slow down u near the top.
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

    /// Inverse of lowPassWarp via binary search.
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
        // Low-pass cutoff display/parameter rule:
        // - always integer
        // - variable precision
        // - 七舍八入 (fractional part >= 0.8 rounds up)
        let clamped = min(max(hz, minLowPassCutoff), maxLowPassCutoff)
        let step = cutoffStepLowPass(for: clamped)
        let scaled = clamped / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        return qSteps * step
    }

    private func cutoffStepLowPass(for hz: Double) -> Double {
        // Display rule
        if hz < 5000 { return 100 }
        if hz < 10000 { return 200 }
        return 500
    }

    private func cutoffStepHighPass(for hz: Double) -> Double {
        // Display rule
        if hz < 100 { return 5 }
        if hz < 500 { return 10 }
        if hz < 1000 { return 20 }
        if hz < 2000 { return 50 }
        return 100
    }

    /// High-pass cutoff display rule:
    /// - always integer
    private func quantizeHighPassCutoffHz(_ hz: Double) -> Double {
        let clamped = min(max(hz, minHighPassCutoff), maxHighPassCutoff)
        let step = cutoffStepHighPass(for: clamped)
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

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                // 第 0 行：标题（左） + 三个重置按钮（右）
                HStack(spacing: 8) {
                    Text("第 \(index + 1) 段")
                        .font(.headline)
                    Spacer()
                    Button("重置增益") {
                        audio.eqBands[index].gainDb = 0.0
                        audio.eqBands = audio.eqBands
                        audio.notifyEQDidChange()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("重置Q") {
                        audio.eqBands[index].q = 1.0
                        audio.eqBands = audio.eqBands
                        audio.notifyEQDidChange()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("重置") {
                        audio.eqBands[index].frequencyHz = oscopeEQ_DefaultFrequencyHz(forBand: index)
                        audio.eqBands[index].gainDb = 0.0
                        audio.eqBands[index].q = 1.0
                        audio.eqBands = audio.eqBands
                        audio.notifyEQDidChange()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // 第 1 行：启用此段（固定左）+ 类型（固定右）
                HStack(spacing: 8) {
                    Toggle("启用此段", isOn: enabledBinding)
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

                // 第 2 行：频率/增益/Q 数值
                HStack {
                    Text(String(format: "%.0f Hz", freqBinding.wrappedValue))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%+.1f dB", gainBinding.wrappedValue))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "Q %.2f", quantizeQForDisplay(qBinding.wrappedValue)))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                // 第 3 行：频率滑块
                Slider(value: Binding(
                    get: { eqSliderFromHz(freqBinding.wrappedValue) },
                    set: { freqBinding.wrappedValue = oscopeEQ_QuantizeFrequencyHz(eqHzFromSlider($0)) }
                ), in: 0...1)

                // 第 4 行：增益 + Q 共用一行，宽度 3:2
                GeometryReader { geo in
                    let total = max(geo.size.width, 1)
                    let spacing: CGFloat = 10
                    let gainW = (total - spacing) * 3.0 / 5.0
                    let qW = (total - spacing) * 2.0 / 5.0

                    HStack(spacing: spacing) {
                        // Gain: ±20 dB（系统 Slider + 双向非线性映射，0dB 在中点）
                        Slider(
                            value: Binding(
                                get: { oscopeEQ_GainSliderFromDb(gainBinding.wrappedValue) },
                                set: { gainBinding.wrappedValue = oscopeEQ_GainDbFromSlider($0) }
                            ),
                            in: 0...1
                        )
                        .frame(width: gainW)

                        // Q: 0.5–8（对数手感）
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
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!audio.isRunning)

                Button(audio.isRecordingPaused ? "继续" : "暂停") {
                    audio.toggleRecordingPause()
                }
                .buttonStyle(.bordered)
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
