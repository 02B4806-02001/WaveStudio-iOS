#if false
// Recovery snapshot kept for reference only.
// It defines a duplicate OscopeMainView type, so it must not be compiled.

//
//  OscopeMainView 2.swift
//  Oscope
//
//  Created by lele li on 2026/1/31.
//


import SwiftUI

struct OscopeMainView: View {
    private let orderSteps: [Double] = [
        0.1, 0.2, 0.4, 0.6, 0.8, 1.0, 1.3, 1.6,
        2.0, 2.5, 3.0, 3.5, 4.0, 5.0, 6.0, 7.0, 8.0
    ]

    @State private var windowMs: Double = 30
    @State private var timeSliderValue: Double = 0.0
    private let minWindowMs: Double = 5
    private let maxWindowMs: Double = 120

    @State private var ampScale: Double = 1.0
    @State private var ampSliderValue: Double = 0.0
    private let minAmpScale: Double = 0.5
    private let maxAmpScale: Double = 20.0

    @State private var filteredAmpScale: Double = 1.0
    @State private var filteredAmpSliderValue: Double = 0.0
    private let minFilteredAmpScale: Double = 0.5
    private let maxFilteredAmpScale: Double = 20.0

    @State private var lowPassEnabled: Bool = false
    @State private var highPassEnabled: Bool = false

    @State private var lowPassOrder: Double = 1.0
    @State private var highPassOrder: Double = 1.0

    @State private var lowPassCutoffHz: Double = 18000
    @State private var highPassCutoffHz: Double = 150

    @State private var lowPassSliderValue: Double = 0.0
    @State private var highPassSliderValue: Double = 0.0

    // Low-pass range
    private let minLowPassCutoff: Double = 2000
    private let maxLowPassCutoff: Double = 25000

    private let minHighPassCutoff: Double = 20
    private let maxHighPassCutoff: Double = 1600

    @StateObject private var audio = AudioEngineManager()

    @State private var showRecordings: Bool = false

    // EQ UI state
    @State private var selectedEQBandIndex: Int = 0

    // 新增：低高通控制组展开状态
    @State private var showLowPassControls: Bool = false
    @State private var showHighPassControls: Bool = false

    // 新增：波形显示设置展开状态
    @State private var showWaveformControls: Bool = true

    // 新增：均衡器展开状态（默认折叠）
    @State private var showEQControls: Bool = false

    // 新增：原始波形高度（用于动态调整波形视图高度）
    @State private var rawWaveformHeight: Double = 100
    @State private var filteredWaveformHeight: Double = 100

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

        // Remove unused lpMinLog10/lpMaxLog10/lpCurLog10 since low-pass slider init uses lowPassSliderFromHz.
        // (Deleted the temporary pure-log init variables.)
    }

    var body: some View {
        VStack(spacing: 12) {
            // 顶部自定义标题（比导航栏更贴顶，也更省空间）
            HStack {
                Text("电磁录音滤波器 v0.1.0")
                    .font(.title3.weight(.semibold))
                Spacer()
            }

            headerControls

            // 固定在顶部的两条波形
            VStack(spacing: 4) {
                HStack {
                    Text("滤波前波形")
                        .font(.headline)
                    Spacer()
                    Text(String(format: "H %.0f", rawWaveformHeight))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Stepper(value: $rawWaveformHeight, in: 60...140, step: 5) {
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

                HStack {
                    Text("滤波后波形")
                        .font(.headline)
                    Spacer()
                    Text(String(format: "H %.0f", filteredWaveformHeight))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Stepper(value: $filteredWaveformHeight, in: 60...140, step: 5) {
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
            }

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
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("")
        .sheet(isPresented: $showRecordings) {
            NavigationStack {
                ScrollView {
                    RecordingListView(audio: audio)
                        .padding()
                }
                .navigationTitle("录音")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") {
                            showRecordings = false
                        }
                    }
                }
            }
        }
        .onAppear {
            audio.windowMs = windowMs
            audio.ampScale = ampScale
            audio.filteredAmpScale = filteredAmpScale
            audio.filteredGainSliderValue = 0.0

            // Wire filter UI defaults into engine on first appear
            audio.lowPassEnabled = lowPassEnabled
            audio.highPassEnabled = highPassEnabled
            audio.lowPassOrder = lowPassOrder
            audio.highPassOrder = highPassOrder
            audio.lowPassCutoffHz = lowPassCutoffHz
            audio.highPassCutoffHz = highPassCutoffHz

            audio.reloadRecordingsFromDisk()
        }
        // Keep engine parameters in sync with UI changes
        .onChange(of: lowPassEnabled) { _, v in audio.lowPassEnabled = v }
        .onChange(of: highPassEnabled) { _, v in audio.highPassEnabled = v }
        .onChange(of: lowPassOrder) { _, v in audio.lowPassOrder = v }
        .onChange(of: highPassOrder) { _, v in audio.highPassOrder = v }
        .onChange(of: lowPassCutoffHz) { _, v in audio.lowPassCutoffHz = v }
        .onChange(of: highPassCutoffHz) { _, v in audio.highPassCutoffHz = v }
    }

    // MARK: - Header

    private var headerControls: some View {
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

            Button(audio.isRecording ? "停止" : "录音") {
                audio.toggleRecording()
            }
            .buttonStyle(.bordered)
            .disabled(!audio.isRunning)

            Button(audio.isMonitoring ? "关闭" : "监听") {
                audio.toggleMonitoring()
            }
            .buttonStyle(.bordered)
            .disabled(!audio.isRunning)

            Spacer()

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
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("时间窗口")
                            Spacer()
                            Text(String(format: "%.0f ms", windowMs))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $timeSliderValue, in: 0...1)
                            .onChange(of: timeSliderValue) { _, newValue in
                                let minLog = log(minWindowMs)
                                let maxLog = log(maxWindowMs)
                                let logValue = minLog + (maxLog - minLog) * newValue
                                windowMs = exp(logValue)
                                audio.windowMs = windowMs
                            }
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

                            Text(String(format: "%.2fx", ampScale))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $ampSliderValue, in: 0...1)
                            .onChange(of: ampSliderValue) { _, newValue in
                                let minLog = log(minAmpScale)
                                let maxLog = log(maxAmpScale)
                                let logValue = minLog + (maxLog - minLog) * newValue
                                ampScale = quantizeScale(exp(logValue))
                                audio.ampScale = ampScale
                            }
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

                            Text(String(format: "%.2fx", filteredAmpScale))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $filteredAmpSliderValue, in: 0...1)
                            .onChange(of: filteredAmpSliderValue) { _, newValue in
                                let minLog = log(minFilteredAmpScale)
                                let maxLog = log(maxFilteredAmpScale)
                                let logValue = minLog + (maxLog - minLog) * newValue
                                filteredAmpScale = quantizeScale(exp(logValue))
                                audio.filteredAmpScale = filteredAmpScale
                            }
                    }
                }
            } label: {
                Text("波形显示设置")
                    .font(.headline)
            }
        }
    }

    private var filterSection: some View {
        GroupBox("等效 RC 滤波器与增益设置") {
            VStack(alignment: .leading, spacing: 12) {
                // 低通（可折叠）
                DisclosureGroup(isExpanded: $showLowPassControls) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Toggle("是否启用", isOn: $lowPassEnabled)
                            Spacer(minLength: 0)
                            Text(String(format: "%.1f阶", lowPassOrder))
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
                                lowPassCutoffHz = quantizeLowPassCutoffHz(lowPassHzFromSlider(newValue))
                            }
                            .disabled(!lowPassEnabled)
                    }
                } label: {
                    HStack {
                        Text("低通")
                        Spacer()
                        if !showLowPassControls {
                            Text(String(format: "%.0fHz  %.1f阶  %@", quantizeLowPassCutoffHz(lowPassCutoffHz), lowPassOrder, lowPassEnabled ? "已启用" : "未启用"))
                                .font(.system(.callout, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(lowPassEnabled ? .primary : .secondary)
                        }
                    }
                }

                Divider()

                // 高通（可折叠）
                DisclosureGroup(isExpanded: $showHighPassControls) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Toggle("是否启用", isOn: $highPassEnabled)
                            Spacer(minLength: 0)
                            Text(String(format: "%.1f阶", highPassOrder))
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
                                highPassCutoffHz = quantizeHighPassCutoffHz(highPassHzFromSlider(newValue))
                            }
                            .disabled(!highPassEnabled)
                    }
                } label: {
                    HStack {
                        Text("高通")
                        Spacer()
                        if !showHighPassControls {
                            Text(String(format: "%.0fHz  %.1f阶  %@", quantizeHighPassCutoffHz(highPassCutoffHz), highPassOrder, highPassEnabled ? "已启用" : "未启用"))
                                .font(.system(.callout, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(highPassEnabled ? .primary : .secondary)
                        }
                    }
                }

                Divider()

                // 滤波后增益（永远展开）
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("滤波后增益")
                        Spacer()
                        Button("重置") { audio.resetFilteredGainDb() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        let qDb = quantizeGainDb(audio.filteredGainDb)
                        let mult = pow(10.0, qDb / 20.0)
                        Text(String(format: "%.1f dB (%@)", qDb, formattedGainMultiplier(mult, qDb: qDb)))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $audio.filteredGainSliderValue, in: 0...1)
                        .onChange(of: audio.filteredGainSliderValue) { _, _ in
                            audio.filteredGainDb = quantizeGainDb(audio.filteredGainDb)
                        }
                }
            }
        }
    }

    // MARK: - EQ

    private var eqSection: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showEQControls) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Toggle("启用 EQ", isOn: $audio.eqEnabled)
                        Spacer()
                        Button("重置") {
                            audio.eqBands = [
                                EQBand(type: .lowShelf, frequencyHz: 50, q: 1.0, gainDb: 0.0),
                                EQBand(type: .peaking, frequencyHz: 300, q: 1.0, gainDb: 0.0),
                                EQBand(type: .peaking, frequencyHz: 1500, q: 1.0, gainDb: 0.0),
                                EQBand(type: .highShelf, frequencyHz: 6000, q: 1.0, gainDb: 0.0)
                            ]
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    FrequencyResponseView(
                        frequenciesHz: audio.eqResponseFrequenciesHz,
                        magnitudes: audio.eqResponseMagnitudes,
                        minDb: -24,
                        maxDb: 24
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

    private func snappedOrder(_ value: Double) -> Double {
        let clamped = min(max(value, orderSteps.first ?? 0.2), orderSteps.last ?? 6.0)
        var best = orderSteps[0]
        var bestDiff = Double.greatestFiniteMagnitude
        for s in orderSteps {
            let d = abs(s - clamped)
            if d < bestDiff {
                bestDiff = d
                best = s
            }
        }
        return best
    }

    private func stepOrder(_ current: Double, direction: Int) -> Double {
        let cur = snappedOrder(current)
        guard let idx = orderSteps.firstIndex(where: { abs($0 - cur) < 0.000_1 }) else { return cur }
        let next = min(max(idx + direction, 0), orderSteps.count - 1)
        return orderSteps[next]
    }

    private func canDecrease(_ value: Double) -> Bool {
        snappedOrder(value) != orderSteps.first
    }

    private func canIncrease(_ value: Double) -> Bool {
        snappedOrder(value) != orderSteps.last
    }

    // MARK: - Scale quantization / steps

    private func scaleStep(for value: Double) -> Double {
        // 规则：0.3-2倍：0.01；2-3倍：0.02；3-5倍：0.05；5倍以上：0.10
        if value < 2.0 { return 0.01 }
        if value < 3.0 { return 0.02 }
        if value < 5.0 { return 0.05 }
        return 0.10
    }

    /// 七舍八入：小数部分 >= 0.8 才进位，否则舍去。
    private func roundUpOnlyWhenFracAtLeast08(_ x: Double) -> Double {
        let f = floor(x)
        let frac = x - f
        return (frac >= 0.8) ? (f + 1.0) : f
    }

    private func quantizeScale(_ value: Double) -> Double {
        // Clamp first
        let v = min(max(value, minAmpScale), maxAmpScale)

        // Allow hitting the hard upper bound exactly (20.00x).
        if v >= maxAmpScale { return maxAmpScale }

        let step = scaleStep(for: v)
        let scaled = v / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        let q = qSteps * step
        // 始终显示两位小数
        return (q * 100).rounded() / 100
    }

    // MARK: - Gain quantization

    private func gainStepDb(for db: Double) -> Double {
        // 规则：0-10db：0.1db，10-15db：0.2db，15-30db：0.5db，30-45db：1.0db
        if db < 10.0 { return 0.1 }
        if db < 15.0 { return 0.2 }
        if db < 30.0 { return 0.5 }
        return 1.0
    }

    private func quantizeGainDb(_ db: Double) -> Double {
        let v = min(max(db, 0.0), 40.0)
        let step = gainStepDb(for: v)
        let scaled = v / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        let q = qSteps * step
        // 始终显示一位小数
        return (q * 10).rounded() / 10
    }

    private func formattedGainMultiplier(_ mult: Double, qDb: Double) -> String {
        // 规则：dB < 20.0（倍数 < 10x）显示两位小数，其它显示一位小数；七舍八入
        let decimals = (qDb < 20.0) ? 2 : 1
        let factor = pow(10.0, Double(decimals))
        let quant = roundUpOnlyWhenFracAtLeast08(mult * factor) / factor
        return String(format: "×%.*f", decimals, quant)
    }

    private func lowPassWarp(_ t: Double) -> Double {
        // Log-domain travel re-allocation.
        // - Midpoint shifted upward (less travel spent on 2k–6k)
        // - 10k–25k gets finer control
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

    // MARK: - High-pass slider mapping (log + mid fine)

    private func highPassWarp(_ t: Double) -> Double {
        // Make the ~180–450 Hz region feel finer.
        // Smooth monotonic warp in log-domain.
        let s = min(max(t, 0.0), 1.0)
        if s <= 0 { return 0 }
        if s >= 1 { return 1 }

        // Slightly push more travel into the mid-range.
        let gamma = 0.85
        var u = pow(s, gamma)

        // Center fine control around ~300 Hz.
        let minLog10 = log10(minHighPassCutoff)
        let maxLog10 = log10(maxHighPassCutoff)
        let u0 = (log10(300.0) - minLog10) / (maxLog10 - minLog10)

        let sigma = 0.16
        let x = (u - u0) / sigma
        let g = exp(-(x * x))

        // Slow down near u0.
        u = u - 0.22 * g * u * (1.0 - u)

        return min(max(u, 0.0), 1.0)
    }

    private func highPassHzFromSlider(_ slider: Double) -> Double {
        let s = min(max(slider, 0.0), 1.0)
        let u = highPassWarp(s)

        let minLog10 = log10(minHighPassCutoff)
        let maxLog10 = log10(maxHighPassCutoff)
        let logValue = minLog10 + (maxLog10 - minLog10) * u
        return pow(10.0, logValue)
    }

    private func highPassSliderFromHz(_ hz: Double) -> Double {
        let hz = min(max(hz, minHighPassCutoff), maxHighPassCutoff)

        let minLog10 = log10(minHighPassCutoff)
        let maxLog10 = log10(maxHighPassCutoff)
        let curLog10 = log10(hz)
        let u = (curLog10 - minLog10) / (maxLog10 - minLog10)
        return highPassUnwarp(min(max(u, 0.0), 1.0))
    }

    private func highPassUnwarp(_ u: Double) -> Double {
        let u = min(max(u, 0.0), 1.0)
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }

        var lo = 0.0
        var hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) * 0.5
            let um = highPassWarp(mid)
            if um < u {
                lo = mid
            } else {
                hi = mid
            }
        }
        return (lo + hi) * 0.5
    }

    // MARK: - Low-pass slider mapping (log + high-end fine)

    private func lowPassHzFromSlider(_ slider: Double) -> Double {
        let s = min(max(slider, 0.0), 1.0)
        let u = lowPassWarp(s)

        let minLog10 = log10(minLowPassCutoff)
        let maxLog10 = log10(maxLowPassCutoff)
        let logValue = minLog10 + (maxLog10 - minLog10) * u
        return pow(10.0, logValue)
    }

    private func lowPassSliderFromHz(_ hz: Double) -> Double {
        let hz = min(max(hz, minLowPassCutoff), maxLowPassCutoff)

        let minLog10 = log10(minLowPassCutoff)
        let maxLog10 = log10(maxLowPassCutoff)
        let curLog10 = log10(hz)

        let u = (curLog10 - minLog10) / (maxLog10 - minLog10)
        return lowPassUnwarp(min(max(u, 0.0), 1.0))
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
        // - 100 Hz precision
        // - 七舍八入 (fractional part >= 0.8 rounds up)
        let clamped = min(max(hz, minLowPassCutoff), maxLowPassCutoff)
        let step = 100.0
        let scaled = clamped / step
        let qSteps = roundUpOnlyWhenFracAtLeast08(scaled)
        return qSteps * step
    }

    private func cutoffStepHighPass(for hz: Double) -> Double {
        // Display rule（不要改）
        if hz < 150 { return 1 }
        if hz < 400 { return 2 }
        if hz < 700 { return 5 }
        return 10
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
            }
        )
        let typeBinding = Binding<EQBandType>(
            get: { audio.eqBands[index].type },
            set: { v in
                audio.eqBands[index].type = v
                audio.eqBands = audio.eqBands
            }
        )
        let freqBinding = Binding<Double>(
            get: { audio.eqBands[index].frequencyHz },
            set: { v in
                audio.eqBands[index].frequencyHz = oscopeEQ_QuantizeFrequencyHz(v)
                audio.eqBands = audio.eqBands
            }
        )
        let gainBinding = Binding<Double>(
            get: { audio.eqBands[index].gainDb },
            set: { v in
                let snapped = (abs(v) < 0.2) ? 0.0 : v
                audio.eqBands[index].gainDb = snapped
                audio.eqBands = audio.eqBands
            }
        )
        let qBinding = Binding<Double>(
            get: { audio.eqBands[index].q },
            set: { v in
                audio.eqBands[index].q = v
                audio.eqBands = audio.eqBands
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
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("重置Q") {
                        audio.eqBands[index].q = 1.0
                        audio.eqBands = audio.eqBands
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("重置") {
                        audio.eqBands[index].frequencyHz = oscopeEQ_DefaultFrequencyHz(forBand: index)
                        audio.eqBands[index].gainDb = 0.0
                        audio.eqBands[index].q = 1.0
                        audio.eqBands = audio.eqBands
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
                    Text(String(format: "Q %.1f", qBinding.wrappedValue))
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
                        // Gain: ±18 dB（双向对数手感 + 0dB 视觉中心）
                        Slider(
                            value: Binding(
                                get: { oscopeEQ_GainSliderFromDb(gainBinding.wrappedValue) },
                                set: { gainBinding.wrappedValue = oscopeEQ_GainDbFromSlider($0) }
                            ),
                            in: 0...1
                        )
                        .tint(.clear) // hide default blue fill
                        .frame(width: gainW)
                        .overlay {
                            EQCenteredTrack(
                                value01: oscopeEQ_GainSliderFromDb(gainBinding.wrappedValue),
                                center01: 0.5,
                                height: 4
                            )
                        }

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

// MARK: - Slider visuals helpers

private struct EQCenteredTrack: View {
    let value01: Double
    let center01: Double
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = height

            Capsule()
                .fill(Color.secondary.opacity(0.25))
                .frame(height: h)
                .position(x: w / 2, y: geo.size.height / 2)

            let c = CGFloat(min(max(center01, 0), 1)) * w
            let v = CGFloat(min(max(value01, 0), 1)) * w
            let left = min(c, v)
            let right = max(c, v)
            let fillW = max(right - left, 0)

            if fillW > 0.5 {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: fillW, height: h)
                    .position(x: left + fillW / 2, y: geo.size.height / 2)
            }
        }
        .allowsHitTesting(false)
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

#Preview {
    NavigationStack {
        OscopeMainView()
    }
}
#endif