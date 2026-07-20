import Foundation
import AVFoundation
import os

final class AudioEngineManager: ObservableObject {
    // Published state for UI
    private static let filteredGainSnapRange: ClosedRange<Double> = 0.95...1.05

    /// Minimum gain multiplier, settable by the user. Default = -16 dB ≈ 0.158
    @Published var filteredGainMinMultiplier: Double = pow(10.0, -16.0 / 20.0) {
        didSet { updateFilteredGainSlider() }
    }
    /// Maximum gain multiplier, settable by the user. Default = +32 dB ≈ 39.8
    @Published var filteredGainMaxMultiplier: Double = pow(10.0, 32.0 / 20.0) {
        didSet { updateFilteredGainSlider() }
    }

    private var filteredGainDefaultSliderValue: Double {
        log(1.0 / filteredGainMinMultiplier) / log(filteredGainMaxMultiplier / filteredGainMinMultiplier)
    }

    private let triggerRenderRefineMaxOffsetRatio: Double = 0.10
    private let triggerRenderRefineMaxOffsetSamples: Int = 18
    private let triggerRenderRefineMinOffsetSamples: Int = 3
    private let triggerRenderRefineSearchPadSamples: Int = 4
    private let triggerRenderRefineOffsetAlpha: Double = 0.12
    private let triggerRenderRefineOffsetDecay: Double = 0.92
    private let triggerRenderRefineDeadbandSamples: Double = 0.75
    private let triggerRenderRefinePreferZeroThreshold: Bool = true

    // Add filter and total response snapshots so EQ graph can overlay HP/LP response on top of EQ response, and refresh the graph when filter settings change.
    private func rebuildEQResponseAsync() {
        ringQueue.async { [weak self] in
            guard let self else { return }
            let (freqs, eqMags, filterMags, totalMags) = self.buildEQResponseSnapshot(sampleRate: max(self.sampleRate, 8_000))
            DispatchQueue.main.async {
                self.eqResponseFrequenciesHz = freqs
                self.eqResponseMagnitudes = eqMags
                self.filterResponseMagnitudes = filterMags
                self.totalResponseMagnitudes = totalMags
        }
        }
    }

    private func buildEQResponseSnapshot(sampleRate: Double) -> ([Double], [Double], [Double], [Double]) {
        let sr = max(sampleRate, 8_000)
        let freqs = Self.defaultEQResponseFrequencies()
        let eqMags: [Double]
        if eqEnabled {
            let tmp = ParametricEQ(sampleRate: sr, bands: eqBands)
            eqMags = tmp.magnitudeResponse(frequenciesHz: freqs)
        } else {
            eqMags = Array(repeating: 1.0, count: freqs.count)
        }

        let filterMags = filterMagnitudeResponseSnapshot(frequenciesHz: freqs, sampleRate: sr)
        let totalMags: [Double]
        if eqIncludeFilterResponse {
            totalMags = zip(eqMags, filterMags).map { max($0 * $1, 1e-9) }
        } else {
            totalMags = eqMags
        }
        return (freqs, eqMags, filterMags, totalMags)
    }

    private func rebuildEQResponseImmediately(sampleRate: Double? = nil) {
        let (freqs, eqMags, filterMags, totalMags) = buildEQResponseSnapshot(sampleRate: sampleRate ?? self.sampleRate)
        let block = { [weak self] in
            guard let self else { return }
            self.eqResponseFrequenciesHz = freqs
            self.eqResponseMagnitudes = eqMags
            self.filterResponseMagnitudes = filterMags
            self.totalResponseMagnitudes = totalMags
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func filterMagnitudeResponseSnapshot(frequenciesHz: [Double], sampleRate: Double) -> [Double] {
        let sr = max(sampleRate, 8_000)

        let eqLinkedCutoff = (eqLinkedLowPassEnabled ? eqLinkedLowPassCutoffHz : 25_000.0)
        let effectiveLpMain = min(lowPassCutoffHz, eqLinkedCutoff)
        var lpCutoffs = [effectiveLpMain]
        lpCutoffs.append(contentsOf: lowPassExtraCutoffs)

        var hpCutoffs = [highPassCutoffHz]
        hpCutoffs.append(contentsOf: highPassExtraCutoffs)

        let lpEnabledEffective = lowPassEnabled || (eqLinkedLowPassEnabled && eqLinkedCutoff < 25_000.0)
        let lpOrderEffective = max(lowPassOrder, 0)
        let hpOrderEffective = max(highPassOrder, 0)

        return frequenciesHz.map { f in
            let safeF = min(max(f, 1.0), sr * 0.49)
            let omega = 2.0 * Double.pi * (safeF / sr)
            var mag = 1.0

            if lpEnabledEffective, lpOrderEffective > 0 {
                for stage in 0..<lpOrderEffective {
                    let cutoff = (stage < lpCutoffs.count) ? lpCutoffs[stage] : (lpCutoffs.last ?? effectiveLpMain)
                    mag *= onePoleMagnitude(kind: .lowpass, cutoffHz: cutoff, sampleRate: sr, omega: omega)
            }
        }

            if highPassEnabled, hpOrderEffective > 0 {
                for stage in 0..<hpOrderEffective {
                    let cutoff = (stage < hpCutoffs.count) ? hpCutoffs[stage] : (hpCutoffs.last ?? highPassCutoffHz)
                    mag *= onePoleMagnitude(kind: .highpass, cutoffHz: cutoff, sampleRate: sr, omega: omega)
            }
        }

            return max(mag, 1e-9)
        }
    }

    private func onePoleMagnitude(
        kind: IntegerRCCascadeFilter.Kind,
        cutoffHz: Double,
        sampleRate: Double,
        omega: Double
    ) -> Double {
        let sr = max(sampleRate, 8_000)
        let fc = min(max(cutoffHz, 1.0), sr * 0.49)
        let x = exp(-2.0 * Double.pi * fc / sr)

        let c = cos(omega)
        let denom = sqrt(max(1.0 - 2.0 * x * c + x * x, 1e-18))

        switch kind {
        case .lowpass:
            return max((1.0 - x) / denom, 1e-9)
        case .highpass:
            let b0 = (1.0 + x) * 0.5
            let num = b0 * sqrt(max(2.0 - 2.0 * c, 0.0))
            return max(num / denom, 1e-9)
        }
    }

    // External playback
    @Published var isExternalInputActive: Bool = false {
        didSet {
            engineQueue.async { [weak self] in
                guard let self else { return }
                self._applyMonitoringStateIfNeeded()
        }
        }
    }


    // MARK: - Debug / route visibility

    @Published private(set) var audioRouteDebugText: String = ""
    @Published private(set) var tapDebugText: String = ""

    // MARK: - Recording state

    private func updateDebugTexts(note: String? = nil) {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute

        let ins = route.inputs.map { "\($0.portType.rawValue)" + ($0.portName.isEmpty ? "" : "(\($0.portName))") }.joined(separator: ",")
        let outs = route.outputs.map { "\($0.portType.rawValue)" + ($0.portName.isEmpty ? "" : "(\($0.portName))") }.joined(separator: ",")

        let sr = session.sampleRate
        let chIn = session.inputNumberOfChannels
        let chOut = session.outputNumberOfChannels

        let notePart = (note?.isEmpty == false) ? " | \(note!)" : ""
        let routeText = "IN: [\(ins)]  OUT: [\(outs)]  SR: \(Int(sr))  chIn: \(chIn) chOut: \(chOut)\(notePart)"

        DispatchQueue.main.async {
            self.audioRouteDebugText = routeText
            self.tapDebugText = ""
        }
    }

    // MARK: - EQ parameters (wired into DSP)

    @Published var eqEnabled: Bool = true { didSet { scheduleEQUpdate(resetState: true) } }
    @Published var eqBands: [EQBand] = AudioEngineManager.defaultEQBands() { didSet { scheduleEQUpdate(resetState: false) } }

    // MARK: - EQ pending + smoothing

    private var pendingEQBands: [EQBand] = []
    private var pendingEQDirty: Bool = false
    private var pendingEQResetState: Bool = false
    private var eqParamLock = os_unfair_lock()

    /// Smooth EQ parameter changes over a short ramp to avoid zipper noise.
    private let eqRampSeconds: Double = 0.02

    private struct EQRampState {
        var isActive: Bool = false
        var remainingFrames: Int = 0
        var totalFrames: Int = 0
        var start: [EQBand] = []
        var target: [EQBand] = []

        mutating func reset() {
            isActive = false
            remainingFrames = 0
            totalFrames = 0
            start = []
            target = []
        }
    }

    private var eqRamp = EQRampState()

    private func scheduleEQUpdate(resetState: Bool) {
        // Coalesce frequent UI updates into a single pending state for the audio thread.
        os_unfair_lock_lock(&eqParamLock)
        pendingEQBands = eqBands
        pendingEQDirty = true
        // If any caller requests resetState, honor it once.
        pendingEQResetState = pendingEQResetState || resetState
        os_unfair_lock_unlock(&eqParamLock)

        // Still update the response curve async for UI.
        rebuildEQResponseAsync()
    }

    private func prepareInitialEQDSPState(sampleRate: Double) {
        guard eqEnabled else {
            eq = nil
            eqRamp.reset()
            return
        }

        let sr = max(sampleRate, 8_000)
        os_unfair_lock_lock(&eqParamLock)
        pendingEQBands = eqBands
        pendingEQDirty = false
        pendingEQResetState = false
        os_unfair_lock_unlock(&eqParamLock)

        os_unfair_lock_lock(&dspLock)
        eq = ParametricEQ(sampleRate: sr, bands: eqBands)
        eqRamp.reset()
        os_unfair_lock_unlock(&dspLock)
    }

    // MARK: - EQ-linked Low-pass (auto smoothing)
    /// When enabled, moving EQ sliders will also apply a gentle low-pass.
    /// This is merged with the manual low-pass by taking the minimum cutoff.
    @Published var eqLinkedLowPassEnabled: Bool = true { didSet { updateFilterParams() } }

    /// Strength 0...1. 0 = no effect, 1 = strongest (lowest cutoff).
    @Published var eqLinkedLowPassAmount: Double = 0.35 { didSet { updateFilterParams() } }

    /// Minimum cutoff the EQ-linked LPF will ever request.
    @Published var eqLinkedLowPassMinCutoffHz: Double = 12_000 { didSet { updateFilterParams() } }

    /// Internal state: last computed cutoff requested by EQ activity.
    private var eqLinkedLowPassCutoffHz: Double = 25_000

    /// Call when any EQ slider changes. This updates the EQ-linked LPF target.
    func notifyEQDidChange() {
        // Compute a "how much EQ is being used" metric, then map to a cutoff.
        // We keep it simple and stable: average |gain| and Q value weight.
        let activity = Self.eqActivityMetric(bands: eqBands)
        let cutoff = Self.eqLinkedLowPassCutoff(activity: activity,
                                               amount: eqLinkedLowPassAmount,
                                               minCutoffHz: eqLinkedLowPassMinCutoffHz)
        eqLinkedLowPassCutoffHz = cutoff
        updateFilterParams()
    }

    private static func eqActivityMetric(bands: [EQBand]) -> Double {
        guard !bands.isEmpty else { return 0 }
        // Gains are in dB, typically -24...24; Q about 0.1...10.
        // Normalize into 0...1 with soft saturation.
        var sum: Double = 0
        var count: Double = 0
        for b in bands where b.enabled {
            let g = min(24.0, abs(b.gainDb)) / 24.0 // 0...1
            let q = min(6.0, max(0.1, b.q))
            let qNorm = (q - 0.1) / (6.0 - 0.1) // ~0...1
            // Weight gain more than Q; Q only nudges a bit.
            let a = min(1.0, g * 0.85 + qNorm * 0.15)
            sum += a
            count += 1
        }
        if count <= 0 { return 0 }
        // Average, then mild "ease in" curve.
        let avg = sum / count
        return sqrt(min(max(avg, 0.0), 1.0))
    }

    private static func eqLinkedLowPassCutoff(activity: Double, amount: Double, minCutoffHz: Double) -> Double {
        let a = min(max(activity, 0.0), 1.0)
        let amt = min(max(amount, 0.0), 1.0)
        let minHz = min(max(minCutoffHz, 2_000), 25_000)
        let maxHz = 25_000.0
        let t = 1.0 - (a * amt) // 1 -> maxHz, 0 -> minHz
        return minHz + (maxHz - minHz) * t
    }

    @Published private(set) var eqResponseFrequenciesHz: [Double] = []
    @Published private(set) var eqResponseMagnitudes: [Double] = []
    @Published private(set) var filterResponseMagnitudes: [Double] = []
    @Published private(set) var totalResponseMagnitudes: [Double] = []

    // MARK: - EQ DSP state (must only be touched on ringQueue)
    private var eq: ParametricEQ?

    @Published var isWaveformPaused: Bool = false
    @Published var isRunning: Bool = false
    @Published var isMonitoring: Bool = false
    @Published var isRecording: Bool = false
    @Published private(set) var isRecordingPaused: Bool = false
    @Published private(set) var recordingDurationSeconds: TimeInterval = 0
    @Published private(set) var recordingMeterWaveform: [Float] = []

    @Published private(set) var rawWaveform: [Float] = []
    @Published private(set) var filteredWaveform: [Float] = []

    // UI parameters
    @Published var windowMs: Double = 30.0
    @Published var ampScale: Double = 1.0
    @Published var filteredAmpScale: Double = 1.0

    @Published var filteredGainDb: Double = 0.0
    @Published var filteredGainSliderValue: Double = 0.0 {
        didSet {
            let snappedSlider = snappedFilteredGainSliderValue(filteredGainSliderValue)
            if abs(snappedSlider - filteredGainSliderValue) > 0.000_000_1 {
                filteredGainSliderValue = snappedSlider
                return
        }
            filteredGainDb = filteredGainDbFromSlider(filteredGainSliderValue)
        }
    }
    var filteredGainMultiplier: Double {
        filteredGainMultiplierFromSlider(filteredGainSliderValue)
    }

    // MARK: - Filter parameters (wired into DSP)

    // Using a dirty-flag pattern to update DSP parameters on the audio thread helps avoid
    // flooding the dispatch queue with update blocks when sliders are dragged rapidly.

    /// Low-pass enable switch.
    @Published var lowPassEnabled: Bool = true { didSet { updateFilterParams() } }
    /// High-pass enable switch.
    @Published var highPassEnabled: Bool = true { didSet { updateFilterParams() } }
    /// High‑pass inverse is always enabled (like forward filters).
    let highPassInverseEnabled: Bool = true
    /// Low‑pass inverse is always enabled (like forward filters).
    let lowPassInverseEnabled: Bool = true


    /// Integer order (0...8 suggested) for low-pass.
    @Published var lowPassOrder: Int = 1 { didSet { updateFilterParams() } }
    /// Integer order (0...8 suggested) for high-pass.
    @Published var highPassOrder: Int = 1 { didSet { updateFilterParams() } }
    /// Integer order (0...8) for low-pass inverse filter.
    @Published var lowPassInverseOrder: Int = 1 { didSet { updateFilterParams() } }
    /// Integer order (0...8) for high-pass inverse filter.
    @Published var highPassInverseOrder: Int = 1 { didSet { updateFilterParams() } }
    /// When true, low-pass inverse cutoff automatically tracks low-pass cutoff.
    @Published var lowPassInverseLinked: Bool = true
    /// When true, high-pass inverse cutoff automatically tracks high-pass cutoff.
    @Published var highPassInverseLinked: Bool = true

    /// Cutoff for low-pass.
    @Published var lowPassCutoffHz: Double = 30_000 { didSet { updateFilterParams() } }
    /// Cutoff for high-pass.
    @Published var highPassCutoffHz: Double = 30 { didSet { updateFilterParams() } }
    
    /// Additional cutoffs for stages 2..N of the high-pass filter.
    @Published var highPassExtraCutoffs: [Double] = Array(repeating: 30.0, count: 8) { didSet { updateFilterParams() } }
    
    /// Additional cutoffs for stages 2..N of the low-pass filter.
    @Published var lowPassExtraCutoffs: [Double] = Array(repeating: 30000.0, count: 8) { didSet { updateFilterParams() } }
    
    /// Cutoff for high-pass inverse filter.
    @Published var highPassInverseCutoffHz: Double = 20 { didSet { updateFilterParams() } }
    /// Cutoff for low-pass inverse filter.
    @Published var lowPassInverseCutoffHz: Double = 30_000 { didSet { updateFilterParams() } }

    /// Additional cutoffs for stages 2..N of the low-pass inverse filter.
    @Published var lowPassInverseExtraCutoffs: [Double] = Array(repeating: 30000.0, count: 8) { didSet { updateFilterParams() } }
    /// Additional cutoffs for stages 2..N of the high-pass inverse filter.
    @Published var highPassInverseExtraCutoffs: [Double] = Array(repeating: 30.0, count: 8) { didSet { updateFilterParams() } }

    /// Whether the EQ frequency-response graph should include the HP/LP filter response in the total curve.
    @Published var eqIncludeFilterResponse: Bool = false { didSet { rebuildEQResponseAsync() } }

    /// When enabled, cascaded filter stages use pre-warp compensation so the overall -3dB point matches the UI setting.
    @Published var filterCompensationEnabled: Bool = true { didSet { updateFilterParams() } }
   
    private struct FilterParams {
        var lpEnabled: Bool = false
        var lpOrder: Int = 1
        var lpCutoffs: [Double] = [] // Changed from single double to array
        var lpCompensation: Bool = true

        var hpEnabled: Bool = false
        var hpOrder: Int = 1
        var hpCutoffs: [Double] = []
        var hpCompensation: Bool = true
        var hpInverse: Bool = false
        var lpInverse: Bool = false
        var hpInverseCutoffs: [Double] = []
        var lpInverseCutoffs: [Double] = []
        var lpInverseOrder: Int = 1
        var hpInverseOrder: Int = 1
    }

    private var pendingParams = FilterParams()
    private var pendingParamsDirty = false
    private var paramLock = os_unfair_lock()

    // Track what is currently active on the DSP thread to detect changes requiring reset
    private var appliedParams = FilterParams()

    private func updateFilterParams() {
        os_unfair_lock_lock(&paramLock)

        // Construct full list of HP cutoffs
        var hpCs = [highPassCutoffHz]
        hpCs.append(contentsOf: highPassExtraCutoffs)

        // Construct full list of LP cutoffs
        // Merge manual LPF with EQ-linked LPF by taking the minimum cutoff.
        let eqLinkedCutoff = (eqLinkedLowPassEnabled ? eqLinkedLowPassCutoffHz : 25_000.0)
        let effectiveLpMain = min(lowPassCutoffHz, eqLinkedCutoff)

        var lpCs = [effectiveLpMain]
        lpCs.append(contentsOf: lowPassExtraCutoffs)

        var lpInvCs = [lowPassInverseCutoffHz]
        lpInvCs.append(contentsOf: lowPassInverseExtraCutoffs)

        var hpInvCs = [highPassInverseCutoffHz]
        hpInvCs.append(contentsOf: highPassInverseExtraCutoffs)

        pendingParams = FilterParams(
            lpEnabled: lowPassEnabled || (eqLinkedLowPassEnabled && eqLinkedCutoff < 25_000.0),
            lpOrder: lowPassOrder,
            lpCutoffs: lpCs,
            lpCompensation: filterCompensationEnabled,
            hpEnabled: highPassEnabled,
            hpOrder: highPassOrder,
            hpCutoffs: hpCs,
            hpCompensation: filterCompensationEnabled,
            hpInverse: true,
            lpInverse: true,
            hpInverseCutoffs: hpInvCs,
            lpInverseCutoffs: lpInvCs,
            lpInverseOrder: lowPassInverseOrder,
            hpInverseOrder: highPassInverseOrder
        )
        pendingParamsDirty = true
        os_unfair_lock_unlock(&paramLock)
        rebuildEQResponseAsync()
    }

    // Internals
    private let engineQueue = DispatchQueue(label: "com.st.Oscope.audioEngine")
    private var engine: AVAudioEngine?

    private var uiTimer: DispatchSourceTimer?
    private let uiQueue = DispatchQueue(label: "com.st.Oscope.uiWaveformTimer", qos: .userInitiated)
    private let uiPublishInterval: Double = 1.0 / 20.0
    private let uiPublishIntervalWhenTriggerEnabled: Double = 1.0 / 15.0
    private var lastWaveformPublishTime: CFAbsoluteTime = 0
    private var triggerDisplayCache: [Float] = []
    private var triggerDisplayCacheNeeded: Int = 0
    private var triggerDisplayReuseCounter: Int = 0
    private let triggerDisplayRecomputeStrideNormal: Int = 1
    private let triggerDisplayRecomputeStrideHeavy: Int = 1
    private let triggerDisplayRecomputeStrideVeryHeavy: Int = 1
    private var rawDisplayCache: [Float] = []
    private var rawDisplayCacheNeeded: Int = 0
    private var rawDisplayCacheColumns: Int = 0
    private var rawDisplayReuseCounter: Int = 0
    private let rawDisplayRecomputeStrideWhenTriggerEnabled: Int = 2

    var sampleRate: Double = 44100

    // Ring buffers (mono)
    private let ringCapacity = 262_144
    private var rawRing: [Float] = []
    private var filteredRing: [Float] = []
    private var rawWriteIndex: Int = 0
    private var filteredWriteIndex: Int = 0

    // Monitoring
    private var monitorSourceNode: AVAudioSourceNode?
    private var monitorReadIndex: Int = 0
    private var ringLock = os_unfair_lock_s()
    private var monitorReadIndexValid: Bool = false
    private var triggerStateLock = os_unfair_lock()

    /// Monitoring latency in milliseconds, used to read slightly behind the write head.
    /// This prevents underruns (which typically sound like periodic clicks/warbles).
    @Published var monitorLatencyMs: Double = 40.0

    private let ringQueue = DispatchQueue(label: "com.st.Oscope.ringQueue", qos: .userInitiated)
    private let filteredSampleConsumersQueue = DispatchQueue(label: "com.st.Oscope.filteredSampleConsumers", qos: .userInitiated)
    private var filteredSampleConsumers: [UUID: ([Float], Double) -> Void] = [:]

    // MARK: - Filter DSP state (protected by dspLock)

    /// Filter processing lock to protect DSP state during audio callback
    private var dspLock = os_unfair_lock()

    /// Stored and updated under dspLock
    private var lowPassFilter: IntegerRCCascadeFilter?
    /// Stored and updated under dspLock
    private var highPassFilter: IntegerRCCascadeFilter?
    private var highPassInverseFilter: IntegerRCCascadeFilter?
    private var lowPassInverseFilter: IntegerRCCascadeFilter?
    /// Global always-on 1Hz 1st-order DC blocker (high-pass).
    private var dcBlocker: IntegerRCCascadeFilter?

    // Monitor node
    private var monitorMixer: AVAudioMixerNode?

    // Recording
    struct RecordingItem: Identifiable, Equatable {
        let id: UUID
        /// Post-filter (current) audio — the primary file shown in the list.
        let url: URL
        /// Pre-filter (raw) audio — saved alongside the filtered file.
        let rawURL: URL?
        let createdAt: Date
        let durationSeconds: Double

        var durationText: String {
            let total = max(0, Int(durationSeconds.rounded()))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    @Published private(set) var recordings: [RecordingItem] = []
    @Published private(set) var recentlyDeleted: [RecordingItem] = []

    private let recordQueue = DispatchQueue(label: "com.st.Oscope.recording", qos: .utility)
    private static let recordQueueKey = DispatchSpecificKey<Void>()

    private var recordingFile: AVAudioFile?
    private var recordingRawFile: AVAudioFile?
    private var recordingFormat: AVAudioFormat?
    private var recordingStartedAt: Date?
    private var recordingAccumulatedSeconds: TimeInterval = 0

    // Legacy migration
    private var didRunLegacyRecordingMigration: Bool = false

    /// Attempts to migrate recordings created by older versions of the app.
    ///
    /// Safe, best-effort:
    /// - only moves/copies recognized audio extensions
    /// - never overwrites an existing file (adds suffix)
    /// - skips current `Recordings/` and `Recordings/RecentlyDeleted/`
    private func migrateLegacyRecordingsIfNeeded() {
        guard !didRunLegacyRecordingMigration else { return }
        didRunLegacyRecordingMigration = true

        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        let lib = fm.urls(for: .libraryDirectory, in: .userDomainMask).first
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

        guard let docs else { return }

        let dstDir = Self.recordingsDirectory()
        let recentlyDeletedDir = Self.recentlyDeletedDirectory()

        let legacyExts: Set<String> = ["m4a", "wav", "caf", "aif", "aiff", "mp3"]

        var scanRoots: [URL] = [docs]
        if let lib { scanRoots.append(lib) }
        if let caches { scanRoots.append(caches) }
        scanRoots.append(tmp)

        func isUnder(_ url: URL, dir: URL) -> Bool {
            let p = url.standardizedFileURL.path
            let d = dir.standardizedFileURL.path
            return p == d || p.hasPrefix(d + "/")
        }

        func shouldSkipDirectory(_ dir: URL) -> Bool {
            isUnder(dir, dir: dstDir) || isUnder(dir, dir: recentlyDeletedDir)
        }

        func uniqueDestinationURL(for src: URL) -> URL {
            let base = src.deletingPathExtension().lastPathComponent
            let ext = src.pathExtension
            var candidate = dstDir.appendingPathComponent(base).appendingPathExtension(ext)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            var i = 2
            while true {
                candidate = dstDir.appendingPathComponent("\(base) \(i)").appendingPathExtension(ext)
                if !fm.fileExists(atPath: candidate.path) { return candidate }
                i += 1
        }
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey]

        for root in scanRoots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }

            let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles], errorHandler: { _, _ in true })
            while let any = enumerator?.nextObject() as? URL {
                if any.hasDirectoryPath {
                    if shouldSkipDirectory(any) {
                        enumerator?.skipDescendants()
                    }
                    continue
            }

                let ext = any.pathExtension.lowercased()
                guard legacyExts.contains(ext) else { continue }

                if shouldSkipDirectory(any.deletingLastPathComponent()) { continue }
                if isUnder(any, dir: dstDir) || isUnder(any, dir: recentlyDeletedDir) { continue }

                let dst = uniqueDestinationURL(for: any)
                do {
                    try fm.moveItem(at: any, to: dst)
                } catch {
                    // Fallback: copy + remove
                    do {
                        try fm.copyItem(at: any, to: dst)
                        try? fm.removeItem(at: any)
                    } catch {
                        // ignore
                    }
            }
        }
        }
    }

    // MARK: - Initialization / Deinit

    init() {
        recordQueue.setSpecific(key: Self.recordQueueKey, value: ())
        rebuildEQResponseImmediately(sampleRate: sampleRate)
        prepareInitialEQDSPState(sampleRate: sampleRate)
    }

    deinit {
        engineQueue.async { [weak self] in self?._stopLocked(resetPublishedState: false) }
    }

    // MARK: - Start / Stop

    private var startStopGuard = false

    func start() {
        engineQueue.async { [weak self] in
            guard let self, !self.startStopGuard else { return }
            self.startStopGuard = true
            self._startLocked()
            self.startStopGuard = false
        }
    }

    func stop() {
        engineQueue.async { [weak self] in
            guard let self, !self.startStopGuard else { return }
            self.startStopGuard = true
            self._stopLocked(resetPublishedState: true)
            self.startStopGuard = false
        }
    }

    private func _startLocked() {
        guard engine == nil else { return }

        // Request permission if needed and configure session
        if !ensureRecordPermissionForStart() {
            return
        }

        do {
            try configureAudioSessionForRecordAndMonitor()
        } catch {
            return
        }

        let engine = AVAudioEngine()
        self.engine = engine

        let monitor = AVAudioMixerNode()
        monitor.outputVolume = 0.0
        self.monitorMixer = monitor
        engine.attach(monitor)

        let input = engine.inputNode
        let fmt = input.inputFormat(forBus: 0)
        sampleRate = fmt.sampleRate > 0 ? fmt.sampleRate : 44100

        // Use our own mono float processing format throughout the DSP/monitoring path.
        // This avoids format mismatches (especially on Bluetooth routes) that can sound like glitches.
        guard let processingFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            print("CRTICAL ERROR: Failed to create processing format. SampleRate: \(sampleRate)")
            return
        }

        // Use a smaller buffer to reduce latency.
        // 256 frames @ 48kHz is ~5ms.
        let tapBufferSize: AVAudioFrameCount = 256

        recordingFormat = processingFormat

        // Rebuild filter/EQ now that sampleRate is known
        updateFilterParams()
        prepareInitialEQDSPState(sampleRate: sampleRate)
        rebuildEQResponseImmediately(sampleRate: sampleRate)
        scheduleEQUpdate(resetState: true)

        if rawRing.isEmpty {
            rawRing = [Float](repeating: 0, count: ringCapacity)
            filteredRing = [Float](repeating: 0, count: ringCapacity)
            rawWriteIndex = 0
            filteredWriteIndex = 0
        }

        // IMPORTANT: do NOT connect input -> output for monitoring (that bypasses DSP).
        // Instead, play what we already processed into `filteredRing`.
        let monNode = AVAudioSourceNode(format: processingFormat) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }

            let frames = Int(frameCount)
            if frames <= 0 { return noErr }

            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard !abl.isEmpty else { return noErr }

            guard let mData = abl[0].mData else { return noErr }
            let out = mData.bindMemory(to: Float.self, capacity: frames)

            os_unfair_lock_lock(&self.ringLock)
            defer { os_unfair_lock_unlock(&self.ringLock) }

            let cap = self.filteredRing.count
            guard cap > 0 else {
                for i in 0..<frames { out[i] = 0 }
                return noErr
        }

            let currentLatencyMs = self.isExternalInputActive ? max(150.0, self.monitorLatencyMs) : self.monitorLatencyMs
            let latencyFrames = max(0, Int((currentLatencyMs / 1000.0) * self.sampleRate))
            let writeHead = self.filteredWriteIndex

            if !self.monitorReadIndexValid {
                var start = writeHead - latencyFrames - frames
                while start < 0 { start += cap }
                while start >= cap { start -= cap }
                self.monitorReadIndex = start
                self.monitorReadIndexValid = true
        }

            var rIdx = self.monitorReadIndex

            let distanceToWrite = (writeHead - rIdx + cap) % cap
            if distanceToWrite < frames {
                var recenter = writeHead - latencyFrames - frames
                while recenter < 0 { recenter += cap }
                while recenter >= cap { recenter -= cap }
                rIdx = recenter
        }

            for i in 0..<frames {
                out[i] = self.filteredRing[rIdx]
                rIdx += 1
                if rIdx == cap { rIdx = 0 }
        }

            self.monitorReadIndex = rIdx

            for ch in 1..<abl.count {
                guard let otherData = abl[ch].mData else { continue }
                otherData.copyMemory(from: mData, byteCount: frames * MemoryLayout<Float>.size)
        }

            return noErr
        }

        self.monitorSourceNode = monNode
        engine.attach(monNode)

        // Route monitoring through a mixer so we can gate with outputVolume.
        engine.connect(monNode, to: monitor, format: processingFormat)
        engine.connect(monitor, to: engine.mainMixerNode, format: processingFormat)

        input.installTap(onBus: 0, bufferSize: tapBufferSize, format: fmt) { [weak self] buffer, _ in
            self?.handleInputBuffer(buffer)
        }

        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            self.engine = nil
            return
        }

        DispatchQueue.main.async { self.isRunning = true }
        startUITimer()
        _applyMonitoringStateIfNeeded()
    }

    private func _stopLocked(resetPublishedState: Bool) {
        if isRecording { stopRecordingInternal(async: false) }

        stopUITimer()

        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            if let node = monitorSourceNode {
                engine.disconnectNodeOutput(node)
                engine.detach(node)
        }
            engine.stop()
            engine.reset()
        }
        engine = nil
        monitorMixer = nil
        monitorSourceNode = nil

        // We intentionally do not deactivate the audio session here because doing so can
        // interrupt background audio/control-center behavior and causes extra route churn.

        guard resetPublishedState else { return }
        DispatchQueue.main.async {
            self.isRunning = false
            self.isMonitoring = false
            self.isRecording = false
            self.isWaveformPaused = false
            self.rawWaveform = []
            self.filteredWaveform = []
        }

        monitorReadIndex = 0
        monitorReadIndexValid = false
    }

    // MARK: - Buffer handling

    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer) {
        if isExternalInputActive { return }
        guard let ch0 = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        if n <= 0 { return }

        // Advance coarse DSP time (used for rate limiting)
        let srSnapshot = max(self.sampleRate, 8_000)
        dspTimeSeconds += Double(n) / srSnapshot

        var samples = [Float](repeating: 0, count: n)
        samples.withUnsafeMutableBufferPointer { dst in dst.baseAddress!.update(from: ch0, count: n) }

        // Perform DSP synchronously to avoid scheduling jitter which causes dropouts.
        // We protect the filter state with dspLock.
        
        let contextGainDb = self.filteredGainDb // snapshot value
        let gain = Float(pow(10.0, contextGainDb / 20.0))

        // Check for parameter updates
        if os_unfair_lock_trylock(&self.paramLock) {
            if self.pendingParamsDirty {
                let p = self.pendingParams
                self.pendingParamsDirty = false
                os_unfair_lock_unlock(&self.paramLock)

                os_unfair_lock_lock(&self.dspLock)
                self.applyFilterParamsSmoothed(p, frameCount: n)
                os_unfair_lock_unlock(&self.dspLock)
            } else {
                os_unfair_lock_unlock(&self.paramLock)
            }
        }

        // Process processing
        os_unfair_lock_lock(&self.dspLock)
        
        // 1. Raw capture
        self.pushSamples(&self.rawRing, &self.rawWriteIndex, samples: samples)

        // 2. DSP
        var out = samples

        // Global DC blocker (1Hz HPF, always active)
        if var dc = self.dcBlocker {
            dc.process(&out)
            self.dcBlocker = dc
        }

        // apply gain first
        if gain.isFinite, gain != 1.0 {
            for i in 0..<out.count { out[i] *= gain }
        }

        // Step cutoff ramp every buffer for smooth transitions
        if cutoffRamp.isActive {
            stepCutoffRamp(bufferFrames: n)
        }

        // DC → HP inverse (undo external HP) → HP → LP inverse (undo external LP) → LP → EQ
        if self.highPassInverseEnabled, var hpInv = self.highPassInverseFilter {
            hpInv.process(&out)
            self.highPassInverseFilter = hpInv
        }
        if self.highPassEnabled, var hp = self.highPassFilter {
            hp.process(&out)
            self.highPassFilter = hp
        }
        if self.lowPassInverseEnabled, var lpInv = self.lowPassInverseFilter {
            lpInv.process(&out)
            self.lowPassInverseFilter = lpInv
        }
        if self.lowPassEnabled, var lp = self.lowPassFilter {
            lp.process(&out)
            self.lowPassFilter = lp
        }

        // EQ with per-parameter ramping
        if self.eqEnabled {
            // Check for pending EQ parameter updates
            if os_unfair_lock_trylock(&self.eqParamLock) {
                if self.pendingEQDirty {
                    let sr = max(self.sampleRate, 8_000)
                    let nowBands = self.eq?.bands ?? []
                    let newBands = self.pendingEQBands
                    let resetState = self.pendingEQResetState
                    self.pendingEQDirty = false
                    self.pendingEQResetState = false
                    os_unfair_lock_unlock(&self.eqParamLock)

                    if resetState || nowBands.count != newBands.count {
                        // Immediate reset if count changes or reset requested
                        self.eq = ParametricEQ(sampleRate: sr, bands: newBands)
                        self.eqRamp.reset()
                    } else if nowBands != newBands {
                        // Start ramp
                        let rampFrames = max(1, Int((self.eqRampSeconds * sr).rounded()))
                        self.eqRamp.isActive = true
                        self.eqRamp.totalFrames = rampFrames
                        self.eqRamp.remainingFrames = rampFrames
                        self.eqRamp.start = nowBands
                        self.eqRamp.target = newBands
                    }
                } else {
                    os_unfair_lock_unlock(&self.eqParamLock)
            }
        }

            // Step ramp if active
            if self.eqRamp.isActive, var eq = self.eq {
                let total = max(self.eqRamp.totalFrames, 1)
                let advance = min(out.count, self.eqRamp.remainingFrames)
                let remainingAfter = self.eqRamp.remainingFrames - advance
                let t = Double(total - remainingAfter) / Double(total)
                let n = min(self.eqRamp.start.count, self.eqRamp.target.count)
                var interpBands: [EQBand] = []
                for i in 0..<n {
                    let a = self.eqRamp.start[i]
                    let b = self.eqRamp.target[i]
                    let interp = EQBand(
                        enabled: b.enabled,
                        type: b.type,
                        frequencyHz: a.frequencyHz + (b.frequencyHz - a.frequencyHz) * t,
                        q: a.q + (b.q - a.q) * t,
                        gainDb: a.gainDb + (b.gainDb - a.gainDb) * t
                    )
                    interpBands.append(interp)
            }
                eq.bands = interpBands
                eq.rebuild(resetState: false)
                eq.process(&out)
                self.eq = eq

                self.eqRamp.remainingFrames = remainingAfter
                if self.eqRamp.remainingFrames <= 0 {
                    // Finish: promote the new bands
                    self.eq = ParametricEQ(sampleRate: eq.sampleRate, bands: self.eqRamp.target)
                    self.eqRamp.reset()
            }
            } else if var eq = self.eq {
                eq.process(&out)
                self.eq = eq
        }
        }

        // 3. Filtered capture
        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)
        
        os_unfair_lock_unlock(&self.dspLock)

        // Recording should write both raw (pre-DSP) and filtered (post-DSP) signals
        if self.isRecording { self.writeRecordingSamplesAsync(raw: samples, filtered: out) }
        self.emitFilteredSamples(out)
    }

    private func pushSamples(_ ring: inout [Float], _ writeIndex: inout Int, samples: [Float]) {
        let cap = ring.count
        guard cap > 0, !samples.isEmpty else { return }
        os_unfair_lock_lock(&ringLock)
        defer { os_unfair_lock_unlock(&ringLock) }
        var idx = writeIndex
        for s in samples {
            ring[idx] = s
            idx += 1
            if idx == cap { idx = 0 }
        }
        writeIndex = idx
    }

    // MARK: - UI publish

    private func startUITimer() {
        guard uiTimer == nil else { return }
        lastWaveformPublishTime = 0
        let t = DispatchSource.makeTimerSource(queue: uiQueue)
        t.schedule(deadline: .now(), repeating: uiPublishInterval)
        t.setEventHandler { [weak self] in self?.publishWaveforms() }
        uiTimer = t
        t.resume()
    }

    private func stopUITimer() { uiTimer?.cancel(); uiTimer = nil }

    private func publishWaveforms() {
        if isWaveformPaused { return }
        let now = CFAbsoluteTimeGetCurrent()
        let minInterval = triggerEnabled ? uiPublishIntervalWhenTriggerEnabled : uiPublishInterval
        if lastWaveformPublishTime > 0, (now - lastWaveformPublishTime) < minInterval {
            return
        }
        lastWaveformPublishTime = now

        let needed = samplesForCurrentWindow
        let recordingMeterNeeded = samplesForRecordingMeterWindow
        let columns = triggerEnabled ? triggerColumns(for: needed) : 480
        let meterColumns = 52
        let shouldCaptureRecordingMeter = isRecording && !isRecordingPaused

        if !triggerEnabled {
            triggerDisplayCache.removeAll(keepingCapacity: true)
            triggerDisplayCacheNeeded = 0
            triggerDisplayReuseCounter = 0
            rawDisplayCache.removeAll(keepingCapacity: true)
            rawDisplayCacheNeeded = 0
            rawDisplayCacheColumns = 0
            rawDisplayReuseCounter = 0
        }

        let canReuseTriggerCache = triggerEnabled && triggerDisplayCacheNeeded == needed && !triggerDisplayCache.isEmpty
        triggerDisplayReuseCounter += 1
        let recomputeStride = triggerRecomputeStride(for: needed)
        let shouldRecomputeTrigger = !canReuseTriggerCache || (triggerDisplayReuseCounter % max(recomputeStride, 1) == 0)

        let canReuseRawCache = triggerEnabled && rawDisplayCacheNeeded == needed && rawDisplayCacheColumns == columns && !rawDisplayCache.isEmpty
        rawDisplayReuseCounter += 1
        let shouldRecomputeRaw = !triggerEnabled || !canReuseRawCache || (rawDisplayReuseCounter % max(rawDisplayRecomputeStrideWhenTriggerEnabled, 1) == 0)

        // Keep each lock section short to reduce contention with the realtime monitor callback.
        let (rawSamplesLatest, filSamplesLatest, filteredWriteIndexSnapshot): ([Float], [Float], Int) = {
            os_unfair_lock_lock(&ringLock)
            defer { os_unfair_lock_unlock(&ringLock) }
            return (
                shouldRecomputeRaw
                    ? snapshotLatest(from: rawRing, writeIndex: rawWriteIndex, needed: needed)
                    : [],
                shouldRecomputeTrigger
                    ? snapshotLatest(from: filteredRing, writeIndex: filteredWriteIndex, needed: min(needed * 2, filteredRing.count))
                    : [],
                filteredWriteIndex
            )
        }()

        let recordingMeterSamples: [Float] = {
            guard shouldCaptureRecordingMeter else { return [] }
            os_unfair_lock_lock(&ringLock)
            defer { os_unfair_lock_unlock(&ringLock) }
            return snapshotLatest(from: filteredRing, writeIndex: filteredWriteIndex, needed: recordingMeterNeeded)
        }()

        let rawSamples = shouldRecomputeRaw ? rawSamplesLatest : []
        let filSamples: [Float] = {
            if triggerEnabled, !shouldRecomputeTrigger, canReuseTriggerCache {
                return triggerDisplayCache
        }
            os_unfair_lock_lock(&triggerStateLock)
            defer { os_unfair_lock_unlock(&triggerStateLock) }
            let computed = snapshotWindowForDisplay(
                from: filSamplesLatest,
                writeIndex: filSamplesLatest.count,
                needed: needed,
                triggerState: &filteredTriggerState,
                applyTrigger: true,
                globalWriteIndex: filteredWriteIndexSnapshot
            )
            if triggerEnabled {
                triggerDisplayCache = computed
                triggerDisplayCacheNeeded = needed
        }
            return computed
        }()

        let rawEnv: [Float] = {
            if triggerEnabled, !shouldRecomputeRaw, canReuseRawCache {
                return rawDisplayCache
        }
            let computed = makeAverageEnvelope(samples: rawSamples, columns: columns)
            if triggerEnabled {
                rawDisplayCache = computed
                rawDisplayCacheNeeded = needed
                rawDisplayCacheColumns = columns
        }
            return computed
        }()
        let filEnv = makeAverageEnvelope(samples: filSamples, columns: columns)
        let recordingMeter: [Float] = {
            guard isRecording else { return [] }
            guard !isRecordingPaused else { return recordingMeterWaveform }
            return makeAbsolutePeakEnvelope(samples: recordingMeterSamples, columns: meterColumns)
        }()
        let recordingDuration: TimeInterval = {
            guard isRecording else { return 0 }
            if isRecordingPaused {
                return max(0, recordingAccumulatedSeconds)
        }
            return max(0, recordingAccumulatedSeconds + Date().timeIntervalSince(recordingStartedAt ?? Date()))
        }()

        DispatchQueue.main.async {
            self.rawWaveform = rawEnv
            self.filteredWaveform = filEnv
            self.recordingMeterWaveform = recordingMeter
            self.recordingDurationSeconds = recordingDuration
        }
    }

    private func triggerRecomputeStride(for needed: Int) -> Int {
        if needed > 8_000 { return triggerDisplayRecomputeStrideVeryHeavy }
        if needed > 4_000 { return triggerDisplayRecomputeStrideHeavy }
        return triggerDisplayRecomputeStrideNormal
    }

    private func triggerColumns(for needed: Int) -> Int {
        if needed > 8_000 { return 220 }
        if needed > 4_000 { return 280 }
        return 360
    }

    private func shiftedWindow(samples: [Float], crossingIndex: Int, preferredAnchor: Int) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let delta = crossingIndex - preferredAnchor
        if delta == 0 { return samples }

        let count = samples.count
        let offset = ((delta % count) + count) % count
        if offset == 0 { return samples }

        var aligned = [Float](repeating: 0, count: count)
        for i in 0..<count {
            aligned[i] = samples[(i + offset) % count]
        }
        return aligned
    }

    var recordingDurationText: String {
        formatRecordingDuration(recordingDurationSeconds)
    }

    var recordingDurationCentisecondText: String {
        formatRecordingDuration(recordingDurationSeconds, showCentiseconds: true)
    }

    private func formatRecordingDuration(_ duration: TimeInterval, showCentiseconds: Bool = false) -> String {
        let safe = max(0, duration)
        let minutes = Int(safe) / 60
        let seconds = Int(safe) % 60
        if showCentiseconds {
            let centiseconds = Int((safe * 100).rounded()) % 100
            return String(format: "%d:%02d.%02d", minutes, seconds, centiseconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func makeAbsolutePeakEnvelope(samples: [Float], columns: Int) -> [Float] {
        guard columns > 0, !samples.isEmpty else { return [] }
        let n = samples.count
        let cols = min(columns, max(1, n))
        var env = [Float](repeating: 0, count: cols)
        for i in 0..<cols {
            let s = (i * n) / cols
            let e = max(((i + 1) * n) / cols, s + 1)
            var peak: Float = 0
            for j in s..<min(e, n) {
                peak = max(peak, abs(samples[j]))
        }
            env[i] = peak
        }
        return env
    }

    private var samplesForRecordingMeterWindow: Int {
        max(Int(2.0 * sampleRate), 64)
    }

    private var samplesForCurrentWindow: Int {
        let seconds = windowMs / 1000.0
        return max(Int(seconds * sampleRate), 64)
    }

    private func snapshotLatest(from ring: [Float], writeIndex: Int, needed: Int) -> [Float] {
        let cap = ring.count
        guard cap > 0, needed > 0 else { return [] }
        let n = min(needed, cap)
        var out = [Float](repeating: 0, count: n)
        var start = writeIndex - n
        if start < 0 { start += cap }
        if start + n <= cap {
            out.withUnsafeMutableBufferPointer { dst in
                ring.withUnsafeBufferPointer { src in
                    dst.baseAddress!.initialize(from: src.baseAddress!.advanced(by: start), count: n)
            }
        }
        } else {
            let first = cap - start
            let second = n - first
            out.withUnsafeMutableBufferPointer { dst in
                ring.withUnsafeBufferPointer { src in
                    dst.baseAddress!.initialize(from: src.baseAddress!.advanced(by: start), count: first)
                    dst.baseAddress!.advanced(by: first).initialize(from: src.baseAddress!, count: second)
            }
        }
        }
        return out
    }

    private func makeAverageEnvelope(samples: [Float], columns: Int) -> [Float] {
        guard columns > 0, !samples.isEmpty else { return [] }
        let n = samples.count
        let cols = min(columns, max(1, n))
        var env = [Float](repeating: 0, count: cols * 2)
        let maxPerBucketOps = 24
        for i in 0..<cols {
            let s = (i * n) / cols
            let e = max(((i + 1) * n) / cols, s + 1)
            var sum: Float = 0
            var cnt = 0
            let upper = min(e, n)
            let bucketLen = max(upper - s, 1)
            let step = max(1, bucketLen / maxPerBucketOps)
            var j = s
            while j < upper {
                sum += samples[j]
                cnt += 1
                j += step
        }
            let avg: Float = cnt > 0 ? (sum / Float(cnt)) : 0
            env[i * 2] = avg
            env[i * 2 + 1] = avg
        }
        return env
    }

    // MARK: - Reset helpers
    func resetAmpScale() { ampScale = 1.0 }
    func resetFilteredAmpScale() { filteredAmpScale = 1.0 }
    func resetFilteredGainDb() {
        filteredGainSliderValue = filteredGainDefaultSliderValue
        filteredGainDb = 0.0
    }

    // MARK: - Gain mapping
    private func filteredGainMultiplierFromSlider(_ v: Double) -> Double {
        let x = min(max(v, 0.0), 1.0)
        let minMultiplier = filteredGainMinMultiplier
        let maxMultiplier = filteredGainMaxMultiplier
        let minLog = log(minMultiplier)
        let maxLog = log(maxMultiplier)
        let multiplier = exp(minLog + (maxLog - minLog) * x)
        if Self.filteredGainSnapRange.contains(multiplier) {
            return 1.0
        }
        return multiplier
    }

    private func filteredGainDbFromSlider(_ v: Double) -> Double {
        20.0 * log10(filteredGainMultiplierFromSlider(v))
    }

    private func snappedFilteredGainSliderValue(_ value: Double) -> Double {
        let clamped = min(max(value, 0.0), 1.0)
        let minMultiplier = filteredGainMinMultiplier
        let maxMultiplier = filteredGainMaxMultiplier
        let minLog = log(minMultiplier)
        let maxLog = log(maxMultiplier)
        let multiplier = exp(minLog + (maxLog - minLog) * clamped)
        if Self.filteredGainSnapRange.contains(multiplier) {
            return filteredGainDefaultSliderValue
        }
        return clamped
    }

    /// Call when min/max range changes — reclamp current slider value.
    private func updateFilteredGainSlider() {
        let dv = filteredGainDefaultSliderValue
        // Re-apply the current slider value triggering didSet which calls snappedFilteredGainSliderValue
        let old = filteredGainSliderValue
        filteredGainSliderValue = old
    }

    // MARK: - Header actions
    func toggleWaveformPaused() { isWaveformPaused.toggle() }
    func toggleMonitoring() { isMonitoring.toggle(); _applyMonitoringStateIfNeeded() }
    private func _applyMonitoringStateIfNeeded() { guard let monitor = monitorMixer else { return }; monitor.outputVolume = (isMonitoring || isExternalInputActive) ? 1.0 : 0.0 }

    // MARK: - Recording pipeline
    func toggleRecording() {
        if isRecording {
            stopRecordingInternal(async: true)
        } else {
            startRecording()
        }
    }

    func toggleRecordingPause() {
        guard isRecording else { return }
        if isRecordingPaused {
            resumeRecording()
        } else {
            pauseRecording()
        }
    }

    private func startRecording() {
        guard isRunning else { return }
        DispatchQueue.main.async {
            self.isRecording = true
            self.isRecordingPaused = false
            self.recordingAccumulatedSeconds = 0
            self.recordingStartedAt = Date()
            self.recordingDurationSeconds = 0
        }
        recordQueue.async { [weak self] in
            guard let self else { return }
            if self.recordingFormat == nil { self.recordingFormat = AVAudioFormat(standardFormatWithSampleRate: self.sampleRate, channels: 1) }
            let filteredURL = Self.makeNewRecordingURL()
            let rawURL = Self.makeRawURL(forFilteredURL: filteredURL)
            let settings: [String: Any] = [ AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: self.sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000 ]
            do {
                self.recordingFile = try AVAudioFile(forWriting: filteredURL, settings: settings)
                self.recordingRawFile = try AVAudioFile(forWriting: rawURL, settings: settings)
            } catch {
                self.recordingFile = nil
                self.recordingRawFile = nil
                // Clean up any partially created files
                try? FileManager.default.removeItem(at: filteredURL)
                try? FileManager.default.removeItem(at: rawURL)
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.isRecordingPaused = false
            }
        }
        }
    }

    private func pauseRecording() {
        guard isRecording, !isRecordingPaused else { return }
        if let startedAt = recordingStartedAt {
            recordingAccumulatedSeconds += max(0, Date().timeIntervalSince(startedAt))
        }
        DispatchQueue.main.async {
            self.isRecordingPaused = true
            self.recordingStartedAt = nil
            self.recordingDurationSeconds = self.recordingAccumulatedSeconds
        }
    }

    private func resumeRecording() {
        guard isRecording, isRecordingPaused else { return }
        DispatchQueue.main.async {
            self.isRecordingPaused = false
            self.recordingStartedAt = Date()
        }
    }

    private func stopRecordingInternal(async: Bool) {
        let block = { [weak self] in
            guard let self else { return }
            self.recordingFile = nil
            self.recordingRawFile = nil
            DispatchQueue.main.async {
                self.isRecording = false
                self.isRecordingPaused = false
                self.recordingStartedAt = nil
                self.recordingAccumulatedSeconds = 0
                self.recordingDurationSeconds = 0
                self.recordingMeterWaveform = []
        }
            self.reloadRecordingsFromDisk()
        }
        if async { recordQueue.async(execute: block) } else {
            if DispatchQueue.getSpecific(key: Self.recordQueueKey) != nil { block() } else { recordQueue.sync(execute: block) }
        }
    }

    private func writeRecordingSamplesAsync(raw: [Float], filtered: [Float]) {
        recordQueue.async { [weak self] in
            guard let self else { return }
            guard self.isRecording, !self.isRecordingPaused else { return }
            guard let file = self.recordingFile, let rawFile = self.recordingRawFile, let fmt = self.recordingFormat else { return }
            let fc = AVAudioFrameCount(filtered.count)
            let rc = AVAudioFrameCount(raw.count)

            // Write filtered (post-DSP)
            if let bufF = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: fc) {
                bufF.frameLength = fc
                if let dst = bufF.floatChannelData?[0] { dst.update(from: filtered, count: filtered.count) }
                do { try file.write(from: bufF) } catch {
                    self.recordingFile = nil; self.recordingRawFile = nil
                    DispatchQueue.main.async { self.isRecording = false; self.isRecordingPaused = false }
                    return
                }
            }

            // Write raw (pre-DSP)
            if let bufR = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: rc) {
                bufR.frameLength = rc
                if let dst = bufR.floatChannelData?[0] { dst.update(from: raw, count: raw.count) }
                do { try rawFile.write(from: bufR) } catch {
                    self.recordingFile = nil; self.recordingRawFile = nil
                    DispatchQueue.main.async { self.isRecording = false; self.isRecordingPaused = false }
                }
            }
        }
    }

    // MARK: - Recording list ops

    static func recordingsDirectory() -> URL {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Recordings", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }

    static func recentlyDeletedDirectory() -> URL {
        let fm = FileManager.default
        let dir = recordingsDirectory().appendingPathComponent("RecentlyDeleted", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }

    static func makeNewRecordingURL() -> URL {
        let dir = recordingsDirectory()
        let fm = FileManager.default
        let existing: Set<String> = {
            let rec = (try? fm.contentsOfDirectory(atPath: recordingsDirectory().path)) ?? []
            let del = (try? fm.contentsOfDirectory(atPath: recentlyDeletedDirectory().path)) ?? []
            return Set(rec + del)
        }()
        var i = 1
        while true {
            let name = "录音 \(i).m4a"
            if !existing.contains(name) { return dir.appendingPathComponent(name) }
            i += 1
        }
    }

    /// Derives the raw (pre-filter) file URL from the filtered file URL.
    /// "录音 1.m4a" → "录音 1.raw.m4a"
    static func makeRawURL(forFilteredURL url: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        return url.deletingLastPathComponent().appendingPathComponent("\(base).raw.\(ext)")
    }

    /// Returns the paired filtered URL given a raw URL, or nil if not a raw file.
    static func filteredURL(fromRawURL rawURL: URL) -> URL? {
        let name = rawURL.deletingPathExtension().lastPathComponent
        guard name.hasSuffix(".raw") else { return nil }
        let base = String(name.dropLast(4)) // drop ".raw"
        let ext = rawURL.pathExtension
        return rawURL.deletingLastPathComponent().appendingPathComponent("\(base).\(ext)")
    }

    func reloadRecordingsFromDisk() {
        // Ensure legacy recordings are migrated before building the list.
        migrateLegacyRecordingsIfNeeded()

        let fm = FileManager.default
        let recDir = Self.recordingsDirectory()
        let delDir = Self.recentlyDeletedDirectory()
        let recURLs = (try? fm.contentsOfDirectory(at: recDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        let delURLs = (try? fm.contentsOfDirectory(at: delDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []

        let supportedExts: Set<String> = ["m4a", "wav", "caf", "aif", "aiff", "mp3"]

        // Separate filtered (primary) and raw files. Raw files are named "xxx.raw.m4a".
        func isRawFile(_ url: URL) -> Bool {
            let name = url.deletingPathExtension().lastPathComponent
            return name.hasSuffix(".raw")
        }

        func makeItemSync(url: URL, rawURL: URL?) -> RecordingItem? {
            guard supportedExts.contains(url.pathExtension.lowercased()) else { return nil }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            return RecordingItem(id: UUID(), url: url, rawURL: rawURL, createdAt: created, durationSeconds: 0)
        }

        // Build paired items
        func pairedItems(from urls: [URL]) -> [RecordingItem] {
            let rawURLs = urls.filter { isRawFile($0) }
            let filteredURLs = urls.filter { !isRawFile($0) }
            var rawMap: [String: URL] = [:]
            for r in rawURLs {
                rawMap[r.lastPathComponent] = r
            }

            var items: [RecordingItem] = []
            for f in filteredURLs {
                let rawName = "\(f.deletingPathExtension().lastPathComponent).raw.\(f.pathExtension)"
                let raw = rawMap[rawName]
                if let item = makeItemSync(url: f, rawURL: raw) {
                    items.append(item)
                }
            }
            // Also include orphaned raw files as standalone items
            let pairedRawNames = Set(filteredURLs.compactMap { f in
                "\(f.deletingPathExtension().lastPathComponent).raw.\(f.pathExtension)"
            })
            for r in rawURLs {
                if !pairedRawNames.contains(r.lastPathComponent) {
                    if let item = makeItemSync(url: r, rawURL: nil) {
                        items.append(item)
                    }
                }
            }
            return items.sorted { $0.createdAt > $1.createdAt }
        }

        let recItems = pairedItems(from: recURLs)
        let delItems = pairedItems(from: delURLs)

        DispatchQueue.main.async {
            self.recordings = recItems
            self.recentlyDeleted = delItems
        }

        // Load durations asynchronously using iOS 16+ API.
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }

            func loadDurationSeconds(url: URL) async -> Double {
                let asset = AVURLAsset(url: url)
                do {
                    let d = try await asset.load(.duration)
                    let seconds = CMTimeGetSeconds(d)
                    return seconds.isFinite ? seconds : 0
                } catch {
                    return 0
            }
        }

            let recWithDur: [RecordingItem] = await withTaskGroup(of: RecordingItem?.self) { group in
                for item in recItems {
                    group.addTask {
                        let dur = await loadDurationSeconds(url: item.url)
                        return RecordingItem(id: item.id, url: item.url, rawURL: item.rawURL, createdAt: item.createdAt, durationSeconds: dur)
                    }
            }
                var out: [RecordingItem] = []
                for await r in group { if let r { out.append(r) } }
                return out.sorted { $0.createdAt > $1.createdAt }
        }

            let delWithDur: [RecordingItem] = await withTaskGroup(of: RecordingItem?.self) { group in
                for item in delItems {
                    group.addTask {
                        let dur = await loadDurationSeconds(url: item.url)
                        return RecordingItem(id: item.id, url: item.url, rawURL: item.rawURL, createdAt: item.createdAt, durationSeconds: dur)
                    }
            }
                var out: [RecordingItem] = []
                for await r in group { if let r { out.append(r) } }
                return out.sorted { $0.createdAt > $1.createdAt }
        }

            await MainActor.run {
                self.recordings = recWithDur
                self.recentlyDeleted = delWithDur
        }
        }
    }

    func deleteRecording(_ item: RecordingItem) {
        if let raw = item.rawURL { try? move(url: raw, to: Self.recentlyDeletedDirectory()) }
        try? move(url: item.url, to: Self.recentlyDeletedDirectory())
        reloadRecordingsFromDisk()
    }

    /// Batch-delete: moves all to Recently Deleted.
    func deleteRecordings(_ items: [RecordingItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            if let raw = item.rawURL { try? move(url: raw, to: Self.recentlyDeletedDirectory()) }
            try? move(url: item.url, to: Self.recentlyDeletedDirectory())
        }
        reloadRecordingsFromDisk()
    }

    func permanentlyDeleteRecording(_ item: RecordingItem) {
        if let raw = item.rawURL { try? FileManager.default.removeItem(at: raw) }
        try? FileManager.default.removeItem(at: item.url)
        reloadRecordingsFromDisk()
    }

    func permanentlyDeleteRecordings(_ items: [RecordingItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            if let raw = item.rawURL { try? FileManager.default.removeItem(at: raw) }
            try? FileManager.default.removeItem(at: item.url)
        }
        reloadRecordingsFromDisk()
    }

    func restoreRecording(_ item: RecordingItem) {
        if let raw = item.rawURL { try? move(url: raw, to: Self.recordingsDirectory()) }
        try? move(url: item.url, to: Self.recordingsDirectory())
        reloadRecordingsFromDisk()
    }

    func restoreRecordings(_ items: [RecordingItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            if let raw = item.rawURL { try? move(url: raw, to: Self.recordingsDirectory()) }
            try? move(url: item.url, to: Self.recordingsDirectory())
        }
        reloadRecordingsFromDisk()
    }

    /// Rename a recording file (keeps it in the same folder). Also renames the paired raw file.
    func renameRecording(_ item: RecordingItem, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let dst = item.url.deletingLastPathComponent()
            .appendingPathComponent(trimmed)
            .appendingPathExtension(item.url.pathExtension.isEmpty ? "m4a" : item.url.pathExtension)
        try FileManager.default.moveItem(at: item.url, to: dst)
        if let raw = item.rawURL {
            let rawDst = raw.deletingLastPathComponent()
                .appendingPathComponent("\(trimmed).raw")
                .appendingPathExtension(raw.pathExtension.isEmpty ? "m4a" : raw.pathExtension)
            try? FileManager.default.moveItem(at: raw, to: rawDst)
        }
        reloadRecordingsFromDisk()
    }

    private func move(url: URL, to dir: URL) throws {
        let fm = FileManager.default
        let dst = dir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.moveItem(at: url, to: dst)
    }

    // MARK: - Start / Stop helpers

    /// Returns true if we can proceed starting the engine now.
    /// If permission is undetermined, it will request and return false (call will re-enter start on success).
    private func ensureRecordPermissionForStart() -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return true
            case .undetermined:
                AVAudioApplication.requestRecordPermission { [weak self] ok in
                    guard let self else { return }
                    if ok {
                        self.engineQueue.async { self._startLocked() }
                    }
            }
                return false
            case .denied:
                return false
            @unknown default:
                return false
        }
        } else {
            let session = AVAudioSession.sharedInstance()
            switch session.recordPermission {
            case .granted:
                return true
            case .undetermined:
                session.requestRecordPermission { [weak self] ok in
                    guard let self else { return }
                    if ok {
                        self.engineQueue.async { self._startLocked() }
                    }
            }
                return false
            case .denied:
                return false
            @unknown default:
                return false
        }
        }
    }

    // MARK: - Filter rebuild

    /// Rebuilds integer-order RC filter objects based on current UI parameters.
    /// Must execute on `ringQueue` to keep state consistent.
    private func applyFilterParams(_ p: FilterParams) {
        let sr = max(self.sampleRate, 8_000)

        // Global always-on 1Hz 1st-order DC blocker
        if var dc = dcBlocker {
            dc.sampleRate = sr
        } else {
            dcBlocker = IntegerRCCascadeFilter(kind: .highpass, sampleRate: sr, cutoff: 1.0, order: 1)
        }

        // --- Low Pass ---
        // Ensure we have at least one cutoff
        let lpCutoffs = p.lpCutoffs.isEmpty ? [15_000.0] : p.lpCutoffs
        let lpOrder = min(max(p.lpOrder, 0), 8)

        // Check if we need to reset state (if order changed, or if enabling from disabled)
        // If just cutoff changed, we don't reset state to avoid clicks.
        let lpReset = (p.lpOrder != appliedParams.lpOrder)

        if p.lpEnabled, lpOrder > 0 {
            if var lp = lowPassFilter {
                lp.kind = .lowpass
                lp.sampleRate = sr
                lp.cutoffs = lpCutoffs
                lp.order = lpOrder
                lp.filterCompensation = p.lpCompensation
                lp.rebuild(resetState: lpReset)
                lowPassFilter = lp
            } else {
                lowPassFilter = IntegerRCCascadeFilter(kind: .lowpass, sampleRate: sr, cutoffs: lpCutoffs, order: lpOrder)
            }
        } else {
            lowPassFilter = nil
        }

        // --- Low Pass Inverse ---
        let lpInvOrder = min(max(p.lpInverseOrder, 0), 8)
        let lpInvCutoffs = p.lpInverseCutoffs.isEmpty ? [15_000.0] : p.lpInverseCutoffs
        if p.lpInverse, lpInvOrder > 0 {
            if var lpInv = lowPassInverseFilter {
                lpInv.kind = .lowpass
                lpInv.sampleRate = sr
                lpInv.cutoffs = lpInvCutoffs
                lpInv.order = lpInvOrder
                lpInv.filterCompensation = p.lpCompensation
                lpInv.inverse = true
                lpInv.rebuild(resetState: lpReset)
                lowPassInverseFilter = lpInv
            } else {
                lowPassInverseFilter = IntegerRCCascadeFilter(kind: .lowpass, sampleRate: sr, cutoffs: lpInvCutoffs, order: lpInvOrder)
                lowPassInverseFilter?.inverse = true
                lowPassInverseFilter?.rebuild(resetState: true)
            }
        } else {
            lowPassInverseFilter = nil
        }

        // --- High Pass ---
        // Ensure we have at least one cutoff
        let hpCutoffs = p.hpCutoffs.isEmpty ? [20.0] : p.hpCutoffs
        let hpOrder = min(max(p.hpOrder, 0), 8)
        
        let hpReset = (p.hpOrder != appliedParams.hpOrder)

        if p.hpEnabled, hpOrder > 0 {
            if var hp = highPassFilter {
                hp.kind = .highpass
                hp.sampleRate = sr
                hp.cutoffs = hpCutoffs
                hp.order = hpOrder
                hp.filterCompensation = p.hpCompensation
                hp.rebuild(resetState: hpReset)
                highPassFilter = hp
            } else {
                highPassFilter = IntegerRCCascadeFilter(kind: .highpass, sampleRate: sr, cutoffs: hpCutoffs, order: hpOrder)
            }
        } else {
            highPassFilter = nil
        }

        // --- High Pass Inverse ---
        let hpInvOrder = min(max(p.hpInverseOrder, 0), 8)
        let hpInvCutoffs = p.hpInverseCutoffs.isEmpty ? [20.0] : p.hpInverseCutoffs
        if p.hpInverse, hpInvOrder > 0 {
            if var hpInv = highPassInverseFilter {
                hpInv.kind = .highpass
                hpInv.sampleRate = sr
                hpInv.cutoffs = hpInvCutoffs
                hpInv.order = hpInvOrder
                hpInv.filterCompensation = p.hpCompensation
                hpInv.inverse = true
                hpInv.rebuild(resetState: hpReset)
                highPassInverseFilter = hpInv
            } else {
                highPassInverseFilter = IntegerRCCascadeFilter(kind: .highpass, sampleRate: sr, cutoffs: hpInvCutoffs, order: hpInvOrder)
                highPassInverseFilter?.inverse = true
                highPassInverseFilter?.rebuild(resetState: true)
            }
        } else {
            highPassInverseFilter = nil
        }
        
        // Update history
        appliedParams = p
    }

    // MARK: - EQ rebuild / response

    // The actual EQ update and ramping is now handled in the audio thread (see handleInputBuffer/injectSamplesThroughDSP).

    private static func defaultEQResponseFrequencies() -> [Double] {
        // Log-spaced points froC m 20 Hz to 20 kHz.
        let minF = 20.0
        let maxF = 20_000.0
        let points = 240
        let minLog = log10(minF)
        let maxLog = log10(maxF)
        return (0..<points).map { i in
            let t = Double(i) / Double(points - 1)
            return pow(10.0, minLog + (maxLog - minLog) * t)
        }
    }

    static func defaultEQBands() -> [EQBand] {
        return [
            EQBand(type: .lowShelf, frequencyHz: 200, q: 0.3, gainDb: 0.0),
            EQBand(type: .peaking, frequencyHz: 800, q: 0.5, gainDb: 0.0),
            EQBand(type: .peaking, frequencyHz: 2000, q: 0.5, gainDb: 0.0),
            EQBand(type: .highShelf, frequencyHz: 5000, q: 0.3, gainDb: 0.0)
        ]
    }

    // MARK: - Test signal

    @Published private(set) var isTestSignalOn: Bool = false

    private var testSourceNode: AVAudioSourceNode?
    private var testCycleBuffer: [Float] = []
    private var testCycleReadIndex: Int = 0

    func toggleTestSignal() {
        if isTestSignalOn {
            stopTestSignal()
        } else {
            startTestSignal()
        }
    }

    private func startTestSignal() {
        engineQueue.async { [weak self] in
            guard let self else { return }
            if !self.isRunning { self._startLocked() }
            self.startTestSignalLocked()
        }
    }

    private func stopTestSignal() {
        engineQueue.async { [weak self] in
            self?.stopTestSignalLocked()
        }
    }

    private func startTestSignalLocked() {
        guard let engine else { return }
        guard testSourceNode == nil else { return }

        // Fixed amplitude 0.8, frequency 100 Hz
        testCycleBuffer = makeOneCycleVVVFBuffer(frequencyHz: 100.0, amplitude: 0.7)
        testCycleReadIndex = 0

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            print("Error: Could not create test signal format")
            return
        }

        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }

            let frames = Int(frameCount)
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard !abl.isEmpty else { return noErr }

            if self.testCycleBuffer.isEmpty {
                for buf in abl {
                    guard let mData = buf.mData else { continue }
                    let out = mData.bindMemory(to: Float.self, capacity: frames)
                    for i in 0..<frames { out[i] = 0 }
            }
                return noErr
        }

            // Write continuous loop to each channel buffer.
            for buf in abl {
                guard let mData = buf.mData else { continue }
                let out = mData.bindMemory(to: Float.self, capacity: frames)

                var idx = self.testCycleReadIndex
                for i in 0..<frames {
                    out[i] = self.testCycleBuffer[idx]
                    idx += 1
                    if idx >= self.testCycleBuffer.count { idx = 0 }
            }
        }

            // Advance read index once per render.
            self.testCycleReadIndex += frames
            self.testCycleReadIndex %= max(1, self.testCycleBuffer.count)

            // Feed DSP/recording pipeline for visualization/recording.
            if let mData = abl[0].mData {
                let ch0 = mData.bindMemory(to: Float.self, capacity: frames)
                self.injectSamplesThroughDSP(Array(UnsafeBufferPointer(start: ch0, count: frames)))
        }

            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        testSourceNode = node

        DispatchQueue.main.async { self.isTestSignalOn = true }
    }

    private func stopTestSignalLocked() {
        guard let engine else { return }
        if let node = testSourceNode {
            engine.disconnectNodeOutput(node)
            engine.detach(node)
        }
        testSourceNode = nil
        testCycleBuffer = []
        testCycleReadIndex = 0

        DispatchQueue.main.async { self.isTestSignalOn = false }
    }

    private func makeOneCycleVVVFBuffer(frequencyHz: Double, amplitude: Float) -> [Float] {
        let sr = (sampleRate > 0) ? sampleRate : 44100
        let f = max(1.0, frequencyHz)
        let samplesPerCycle = max(1, Int((sr / f).rounded()))

        // 6-step commutation table (Sa,Sb,Sc in {+1,-1})
        let table: [(Float, Float, Float)] = [
            ( 1, -1, -1),
            ( 1,  1, -1),
            (-1,  1, -1),
            (-1,  1,  1),
            (-1, -1,  1),
            ( 1, -1,  1)
        ]

        var buf = [Float](repeating: 0, count: samplesPerCycle)
        for i in 0..<samplesPerCycle {
            let phase = (Double(i) / Double(samplesPerCycle)) * (2.0 * .pi)
            let sector = max(0, min(5, Int(floor(phase / (.pi / 3.0)))))
            let (sa, sb, _) = table[sector]
            let vab = (sa - sb) // -2,0,2
            buf[i] = 0.5 * amplitude * vab
        }
        return buf
    }

    // Backwards-compat helper (if referenced elsewhere)
    private func makeOneCycleVVVF50HzBuffer(amplitude: Float) -> [Float] {
        return makeOneCycleVVVFBuffer(frequencyHz: 100.0, amplitude: amplitude)
    }

    func isReadyForExternalSamples(frameCount: Int) -> Bool {
        os_unfair_lock_lock(&ringLock)
        defer { os_unfair_lock_unlock(&ringLock) }
        
        guard monitorReadIndexValid else { return true }
        let cap = filteredRing.count
        guard cap > 0 else { return false }
        
        let distanceToWrite = (filteredWriteIndex - monitorReadIndex + cap) % cap
        let targetAheadFrames = Int(0.25 * sampleRate) // 250ms buffer ahead
        
        return distanceToWrite + frameCount <= targetAheadFrames
    }

    func feedExternalSamples(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        injectSamplesThroughDSP(samples)
    }

    private func injectSamplesThroughDSP(_ samples: [Float]) {
        // Use the same realtime DSP path as the mic tap to avoid different behavior.
        // Important: this is called from the test source node render callback.
        let n = samples.count
        guard n > 0 else { return }

        // Advance coarse DSP time (used for rate limiting)
        let srSnapshot = max(self.sampleRate, 8_000)
        dspTimeSeconds += Double(n) / srSnapshot

        let contextGainDb = self.filteredGainDb
        let gain = Float(pow(10.0, contextGainDb / 20.0))

        // Apply pending params
        if os_unfair_lock_trylock(&self.paramLock) {
            if self.pendingParamsDirty {
                let p = self.pendingParams
                self.pendingParamsDirty = false
                os_unfair_lock_unlock(&self.paramLock)

                os_unfair_lock_lock(&self.dspLock)
                self.applyFilterParamsSmoothed(p, frameCount: n)
                os_unfair_lock_unlock(&self.dspLock)
            } else {
                os_unfair_lock_unlock(&self.paramLock)
            }
        }

        // DSP
        os_unfair_lock_lock(&self.dspLock)

        self.pushSamples(&self.rawRing, &self.rawWriteIndex, samples: samples)

        var out = samples

        // Global DC blocker (1Hz HPF, always active)
        if var dc = self.dcBlocker {
            dc.process(&out)
            self.dcBlocker = dc
        }

        if gain.isFinite, gain != 1.0 {
            for i in 0..<out.count { out[i] *= gain }
        }

        if cutoffRamp.isActive {
            stepCutoffRamp(bufferFrames: n)
        }

        // DC → HP inverse → HP → LP inverse → LP → EQ
        if self.highPassInverseEnabled, var hpInv = self.highPassInverseFilter {
            hpInv.process(&out)
            self.highPassInverseFilter = hpInv
        }
        if self.highPassEnabled, var hp = self.highPassFilter {
            hp.process(&out)
            self.highPassFilter = hp
        }
        if self.lowPassInverseEnabled, var lpInv = self.lowPassInverseFilter {
            lpInv.process(&out)
            self.lowPassInverseFilter = lpInv
        }
        if self.lowPassEnabled, var lp = self.lowPassFilter {
            lp.process(&out)
            self.lowPassFilter = lp
        }

        if self.eqEnabled {
            // Check for pending EQ parameter updates
            if os_unfair_lock_trylock(&self.eqParamLock) {
                if self.pendingEQDirty {
                    let sr = max(self.sampleRate, 8_000)
                    let nowBands = self.eq?.bands ?? []
                    let newBands = self.pendingEQBands
                    let resetState = self.pendingEQResetState
                    self.pendingEQDirty = false
                    self.pendingEQResetState = false
                    os_unfair_lock_unlock(&self.eqParamLock)

                    if resetState || nowBands.count != newBands.count {
                        // Immediate reset if count changes or reset requested
                        self.eq = ParametricEQ(sampleRate: sr, bands: newBands)
                        self.eqRamp.reset()
                    } else if nowBands != newBands {
                        // Start ramp
                        let rampFrames = max(1, Int((self.eqRampSeconds * sr).rounded()))
                        self.eqRamp.isActive = true
                        self.eqRamp.totalFrames = rampFrames
                        self.eqRamp.remainingFrames = rampFrames
                        self.eqRamp.start = nowBands
                        self.eqRamp.target = newBands
                    }
                } else {
                    os_unfair_lock_unlock(&self.eqParamLock)
            }
        }

            // Step ramp if active
            if self.eqRamp.isActive, var eq = self.eq {
                let total = max(self.eqRamp.totalFrames, 1)
                let advance = min(out.count, self.eqRamp.remainingFrames)
                let remainingAfter = self.eqRamp.remainingFrames - advance
                let t = Double(total - remainingAfter) / Double(total)
                let n = min(self.eqRamp.start.count, self.eqRamp.target.count)
                var interpBands: [EQBand] = []
                for i in 0..<n {
                    let a = self.eqRamp.start[i]
                    let b = self.eqRamp.target[i]
                    let interp = EQBand(
                        enabled: b.enabled,
                        type: b.type,
                        frequencyHz: a.frequencyHz + (b.frequencyHz - a.frequencyHz) * t,
                        q: a.q + (b.q - a.q) * t,
                        gainDb: a.gainDb + (b.gainDb - a.gainDb) * t
                    )
                    interpBands.append(interp)
            }
                eq.bands = interpBands
                eq.rebuild(resetState: false)
                eq.process(&out)
                self.eq = eq

                self.eqRamp.remainingFrames = remainingAfter
                if self.eqRamp.remainingFrames <= 0 {
                    // Finish: promote the new bands
                    self.eq = ParametricEQ(sampleRate: eq.sampleRate, bands: self.eqRamp.target)
                    self.eqRamp.reset()
            }
            } else if var eq = self.eq {
                eq.process(&out)
                self.eq = eq
        }
        }

        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)

        os_unfair_lock_unlock(&self.dspLock)

        if self.isRecording { self.writeRecordingSamplesAsync(raw: samples, filtered: out) }
        self.emitFilteredSamples(out)
    }

    private var audioSessionObserversInstalled = false

    private func configureAudioSessionForRecordAndMonitor() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            options: [
                .allowBluetoothHFP,
                .allowBluetoothA2DP
            ]
        )
        try session.setMode(.videoRecording)
        do { try session.setPreferredIOBufferDuration(0.005) } catch { }
        try session.setActive(true)
        installAudioSessionObserversIfNeeded()
        updateDebugTexts(note: "session configured")
    }

    private func installAudioSessionObserversIfNeeded() {
        guard !audioSessionObserversInstalled else { return }
        audioSessionObserversInstalled = true

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleAudioSessionRouteChange(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAudioSessionInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    }

    @objc private func handleAudioSessionRouteChange(_ notification: Notification) {
        engineQueue.async { [weak self] in
            guard let self, !self.startStopGuard else { return }
            if self.isRunning {
                self._stopLocked(resetPublishedState: true)
            } else {
                self._applyMonitoringStateIfNeeded()
        }
            self.updateDebugTexts(note: "route changed")
        }
    }

    @objc private func handleAudioSessionInterruption(_ notification: Notification) {
        guard
            let userInfo = notification.userInfo,
            let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        switch type {
        case .began:
            break
        case .ended:
            engineQueue.async { [weak self] in
                guard let self else { return }
                do {
                    try self.configureAudioSessionForRecordAndMonitor()
                } catch {
                    // ignore
            }
        }
        @unknown default:
            break
        }
    }

    func addFilteredSampleConsumer(_ consumer: @escaping ([Float], Double) -> Void) -> UUID {
        let id = UUID()
        filteredSampleConsumersQueue.sync {
            filteredSampleConsumers[id] = consumer
        }
        return id
    }

    func removeFilteredSampleConsumer(_ id: UUID) {
        _ = filteredSampleConsumersQueue.sync {
            filteredSampleConsumers.removeValue(forKey: id)
        }
    }

    private func emitFilteredSamples(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let sr = sampleRate
        let consumers = filteredSampleConsumersQueue.sync { Array(filteredSampleConsumers.values) }
        guard !consumers.isEmpty else { return }
        for consumer in consumers { consumer(samples, sr) }
    }

    @MainActor
    func ensureVideoPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Realtime parameter smoothing (zipper/click reduction)

    /// How often we allow DSP parameter retunes (Hz). Higher = more responsive, lower = smoother.
    private let dspParamUpdateMaxRateHz: Double = 60.0

    /// Crossfade duration (seconds) when swapping EQ coefficient sets.
    private let eqCrossfadeSeconds: Double = 0.010

    /// Cutoff ramp duration (seconds) for LP/HP changes.
    private let cutoffRampSeconds: Double = 0.010

    /// Render-time tracking.
    private var dspTimeSeconds: Double = 0
    private var lastParamApplyTimeSeconds: Double = -1

    /// Active ramp state for filters.
    private struct CutoffRampState {
        var isActive: Bool = false
        var remainingFrames: Int = 0
        var totalFrames: Int = 0

        var startLp: [Double] = []
        var targetLp: [Double] = []

        var startHp: [Double] = []
        var targetHp: [Double] = []

        mutating func reset() {
            isActive = false
            remainingFrames = 0
            totalFrames = 0
            startLp = []
            targetLp = []
            startHp = []
            targetHp = []
        }
    }

    private var cutoffRamp = CutoffRampState()

    /// EQ crossfade state.
    private struct EQCrossfadeState {
        var isActive: Bool = false
        var remainingFrames: Int = 0
        var totalFrames: Int = 0
        var oldEQ: ParametricEQ?
        var newEQ: ParametricEQ?

        mutating func reset() {
            isActive = false
            remainingFrames = 0
            totalFrames = 0
            oldEQ = nil
            newEQ = nil
        }
    }

    private var eqXfade = EQCrossfadeState()

    // MARK: - Smoothed filter param application

    /// Applies filter params with a short cutoff ramp to reduce clicks/zipper noise.
    /// Must be called under `dspLock`.
    private func applyFilterParamsSmoothed(_ p: FilterParams, frameCount n: Int) {
        let sr = max(self.sampleRate, 8_000)

        // If enable/order toggles changed, apply immediately (but still try to avoid state resets).
        let enableOrOrderChanged = (p.lpEnabled != appliedParams.lpEnabled) || (p.hpEnabled != appliedParams.hpEnabled) ||
            (p.lpOrder != appliedParams.lpOrder) || (p.hpOrder != appliedParams.hpOrder)

        // Check for inverse toggle/cutoff/order changes.
        let inverseChanged = (p.lpInverse != appliedParams.lpInverse) || (p.hpInverse != appliedParams.hpInverse)
        let inverseCutoffChanged = (p.lpInverseCutoffs != appliedParams.lpInverseCutoffs) || (p.hpInverseCutoffs != appliedParams.hpInverseCutoffs)
        let inverseOrderChanged = (p.lpInverseOrder != appliedParams.lpInverseOrder) || (p.hpInverseOrder != appliedParams.hpInverseOrder)

        // If we're already ramping, just update targets to the newest request.
        if cutoffRamp.isActive {
            cutoffRamp.targetLp = p.lpCutoffs
            cutoffRamp.targetHp = p.hpCutoffs
            appliedParams.lpEnabled = p.lpEnabled
            appliedParams.hpEnabled = p.hpEnabled
            appliedParams.lpOrder = p.lpOrder
            appliedParams.hpOrder = p.hpOrder
            appliedParams.lpCutoffs = p.lpCutoffs
            appliedParams.hpCutoffs = p.hpCutoffs
            appliedParams.lpInverse = p.lpInverse
            appliedParams.hpInverse = p.hpInverse
            appliedParams.lpInverseCutoffs = p.lpInverseCutoffs
            appliedParams.hpInverseCutoffs = p.hpInverseCutoffs
            appliedParams.lpInverseOrder = p.lpInverseOrder
            appliedParams.hpInverseOrder = p.hpInverseOrder
            // Apply inverse changes immediately (not part of the cutoff ramp)
            if inverseChanged || inverseCutoffChanged || inverseOrderChanged {
                applyInverseFilterParams(p)
            }
            return
        }

        // Start a new ramp if only cutoffs changed.
        let cutoffsChanged = (p.lpCutoffs != appliedParams.lpCutoffs) || (p.hpCutoffs != appliedParams.hpCutoffs)

        if enableOrOrderChanged {
            // Apply directly; this may rebuild filters. Try to avoid resetState on pure cutoff changes.
            applyFilterParams(p)
            cutoffRamp.reset()
            appliedParams = p
            return
        }

        if cutoffsChanged || inverseChanged || inverseCutoffChanged || inverseOrderChanged {
            // Apply inverse changes immediately (no ramp needed for single-value inverse cutoffs)
            if inverseChanged || inverseCutoffChanged || inverseOrderChanged {
                applyInverseFilterParams(p)
            }

            if cutoffsChanged {
                // Setup ramp
                let rampFrames = max(1, Int((cutoffRampSeconds * sr).rounded()))
                cutoffRamp.isActive = true
                cutoffRamp.totalFrames = rampFrames
                cutoffRamp.remainingFrames = rampFrames

                cutoffRamp.startLp = appliedParams.lpCutoffs
                cutoffRamp.targetLp = p.lpCutoffs
                cutoffRamp.startHp = appliedParams.hpCutoffs
                cutoffRamp.targetHp = p.hpCutoffs

                // Make sure arrays are same length for interpolation
                let lpCount = max(cutoffRamp.startLp.count, cutoffRamp.targetLp.count)
                let hpCount = max(cutoffRamp.startHp.count, cutoffRamp.targetHp.count)
                cutoffRamp.startLp += Array(repeating: cutoffRamp.startLp.last ?? 15_000.0, count: max(0, lpCount - cutoffRamp.startLp.count))
                cutoffRamp.targetLp += Array(repeating: cutoffRamp.targetLp.last ?? 15_000.0, count: max(0, lpCount - cutoffRamp.targetLp.count))
                cutoffRamp.startHp += Array(repeating: cutoffRamp.startHp.last ?? 20.0, count: max(0, hpCount - cutoffRamp.startHp.count))
                cutoffRamp.targetHp += Array(repeating: cutoffRamp.targetHp.last ?? 20.0, count: max(0, hpCount - cutoffRamp.targetHp.count))
            }

            // Update appliedParams to the latest requested (so future comparisons work)
            appliedParams = p
        }

        // Step ramp this buffer (may run multiple buffers to complete)
        if cutoffRamp.isActive {
            stepCutoffRamp(bufferFrames: n)
        }
    }


    /// Applies only inverse-filter parameter changes (toggle or cutoff).
    /// Must be called under `dspLock`.
    private func applyInverseFilterParams(_ p: FilterParams) {
        let sr = max(self.sampleRate, 8_000)
        let lpInvOrder = min(max(p.lpInverseOrder, 0), 8)
        let lpInvCutoffs = p.lpInverseCutoffs.isEmpty ? [15_000.0] : p.lpInverseCutoffs
        let hpInvOrder = min(max(p.hpInverseOrder, 0), 8)
        let hpInvCutoffs = p.hpInverseCutoffs.isEmpty ? [20.0] : p.hpInverseCutoffs

        // Low-pass inverse
        if p.lpInverse, lpInvOrder > 0 {
            if var lpInv = lowPassInverseFilter {
                lpInv.kind = .lowpass
                lpInv.sampleRate = sr
                lpInv.cutoffs = lpInvCutoffs
                lpInv.order = lpInvOrder
                lpInv.filterCompensation = p.lpCompensation
                lpInv.inverse = true
                lpInv.rebuild(resetState: false)
                lowPassInverseFilter = lpInv
            } else {
                lowPassInverseFilter = IntegerRCCascadeFilter(kind: .lowpass, sampleRate: sr, cutoffs: lpInvCutoffs, order: lpInvOrder)
                lowPassInverseFilter?.inverse = true
                lowPassInverseFilter?.rebuild(resetState: true)
            }
        } else {
            lowPassInverseFilter = nil
        }

        // High-pass inverse
        if p.hpInverse, hpInvOrder > 0 {
            if var hpInv = highPassInverseFilter {
                hpInv.kind = .highpass
                hpInv.sampleRate = sr
                hpInv.cutoffs = hpInvCutoffs
                hpInv.order = hpInvOrder
                hpInv.filterCompensation = p.hpCompensation
                hpInv.inverse = true
                hpInv.rebuild(resetState: false)
                highPassInverseFilter = hpInv
            } else {
                highPassInverseFilter = IntegerRCCascadeFilter(kind: .highpass, sampleRate: sr, cutoffs: hpInvCutoffs, order: hpInvOrder)
                highPassInverseFilter?.inverse = true
                highPassInverseFilter?.rebuild(resetState: true)
            }
        } else {
            highPassInverseFilter = nil
        }
    }

    /// Advances cutoff ramp by `bufferFrames` and updates filter objects.
    /// Must be called under `dspLock`.
    private func stepCutoffRamp(bufferFrames: Int) {
        guard cutoffRamp.isActive else { return }
        let sr = max(self.sampleRate, 8_000)

        // Progress based on frames; clamp to avoid overshoot.
        let remainingBefore = cutoffRamp.remainingFrames
        let advance = min(bufferFrames, remainingBefore)
        let remainingAfter = remainingBefore - advance

        let total = max(cutoffRamp.totalFrames, 1)
        let t = Double(total - remainingAfter) / Double(total) // 0..1

        func lerpArray(_ a: [Double], _ b: [Double], t: Double) -> [Double] {
            let n = max(a.count, b.count)
            if n == 0 { return [] }
            var out = [Double](repeating: 0, count: n)
            for i in 0..<n {
                let av = (i < a.count) ? a[i] : (a.last ?? 0)
                let bv = (i < b.count) ? b[i] : (b.last ?? 0)
                out[i] = av + (bv - av) * t
        }
            return out
        }

        let lpNow = lerpArray(cutoffRamp.startLp, cutoffRamp.targetLp, t: t)
        let hpNow = lerpArray(cutoffRamp.startHp, cutoffRamp.targetHp, t: t)

        // Apply intermediate cutoffs WITHOUT resetting state.
        if var lp = lowPassFilter {
            lp.sampleRate = sr
            lp.cutoffs = lpNow
            lp.rebuild(resetState: false)
            lowPassFilter = lp
        }
        if var hp = highPassFilter {
            hp.sampleRate = sr
            hp.cutoffs = hpNow
            hp.rebuild(resetState: false)
            highPassFilter = hp
        }

        cutoffRamp.remainingFrames = remainingAfter
        if cutoffRamp.remainingFrames <= 0 {
            cutoffRamp.reset()
        }
    }

    // MARK: - Trigger state

    enum TriggerDirection: String, CaseIterable, Identifiable {
        case rising = "上升沿"
        case falling = "下降沿"

        var id: Self { self }
    }

    private let triggerMinFundamentalHz: Double = 1.0
    private let triggerMaxFundamentalHz: Double = 240.0
    private let triggerPredictionWeight: Double = 0.72
    private let triggerSlopeWeight: Double = 0.18
    private let triggerSymmetryWeight: Double = 0.10
    private let triggerHistoryWeight: Double = 0.14
    private let triggerEdgeConsistencyWeight: Double = 0.08
    private let triggerReferenceEdgeConsistencyWeight: Double = 0.20
    private let triggerPredictionNeighborhoodRatio: Double = 0.14
    private let triggerMaxAcceptedPeriodJumpRatio: Double = 0.30
    private let triggerMinimumConfidenceForAcceptance: Double = 0.46
    private let triggerMinimumConfidenceMargin: Double = 0.07
    private let triggerAmbiguousScoreMargin: Double = 0.055
    private let triggerPhaseStickinessMargin: Double = 0.075
    private let triggerMaxPredictionErrorRatio: Double = 0.22
    private let triggerWeakSignalRMSFloor: Float = 0.006
    private let triggerMaxCrossingsToScore: Int = 192
    private let triggerSearchMaxSamples: Int = 6144
    private let triggerHistoryFingerprintSamples: Int = 24
    private let triggerEdgeConsistencyRadius: Int = 3
    private let triggerAssistLowPassCutoffHz: Double = 360.0
    private let triggerAssistLowPassOrder: Int = 3
    private let triggerLowFrequencyPreferenceHz: Double = 60.0
    private let triggerPreferRisingPrimaryReference: Bool = true
    private let triggerConditioningHighShelfHz: Double = 156.0
    private let triggerConditioningHighShelfGainDb: Double = -40.0
    private let triggerConditioningHighShelfQ: Double = 2.00
    private let triggerConditioningLowPassHz: Double = 800.0
    private let triggerConditioningLowPassOrder: Int = 4

    enum TriggerSourceMode: String, CaseIterable, Identifiable {
        case output = "output"
        case conditioned = "conditioned"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .output:
                return "输出波形"
            case .conditioned:
                return "触发滤波波形"
        }
        }
    }
    private let triggerCrossingHysteresisRatio: Double = 0.18
    private let triggerCrossingHysteresisFloor: Float = 0.002
    private let triggerHalfCycleAliasToleranceRatio: Double = 0.12
    private let triggerHalfCycleAliasPenalty: Double = 0.22
    private let triggerPhaseErrorEmaAlpha: Double = 0.12

    @Published var triggerEnabled: Bool = false
    @Published var triggerThreshold: Float = 0.02
    @Published var triggerDirection: TriggerDirection = .rising
    @Published var triggerHoldoffMs: Double = 1.0
    @Published var triggerSourceMode: TriggerSourceMode = .output {
        didSet {
            if triggerSourceMode != oldValue {
                resetTrigger()
        }
        }
    }

    private struct TriggerLockState {
        var lastTriggerSampleIndex: Int?
        var smoothedPreviousSample: Float = 0
        var estimatedPeriodSamples: Double?
        var lastTriggerFingerprint: [Float] = []
        var phaseErrorRatioEMA: Double = 0
        var conditionedToRenderOffsetEMA: Double = 0
        mutating func reset() {
            lastTriggerSampleIndex = nil
            smoothedPreviousSample = 0
            estimatedPeriodSamples = nil
            lastTriggerFingerprint = []
            phaseErrorRatioEMA = 0
            conditionedToRenderOffsetEMA = 0
        }
    }

    private var rawTriggerState = TriggerLockState()
    private var filteredTriggerState = TriggerLockState()
    private var triggerLastRawPeriodCandidate: Double?
    private var triggerLastLowPassPeriodCandidate: Double?
    private var triggerPeriodEstimatorPhase: Int = 0

    func resetTrigger() {
        os_unfair_lock_lock(&ringLock)
        os_unfair_lock_lock(&triggerStateLock)
        rawTriggerState.reset()
        filteredTriggerState.reset()
        triggerPeriodEstimateCounter = 0
        triggerLastRawPeriodCandidate = nil
        triggerLastLowPassPeriodCandidate = nil
        triggerPeriodEstimatorPhase = 0
        os_unfair_lock_unlock(&triggerStateLock)
        os_unfair_lock_unlock(&ringLock)
    }

    private var triggerHoldoffSamples: Int {
        max(Int((max(triggerHoldoffMs, 0) / 1000.0) * sampleRate), 0)
    }

    private func snapshotWindowForDisplay(
        from ring: [Float],
        writeIndex: Int,
        needed: Int,
        triggerState: inout TriggerLockState,
        applyTrigger: Bool,
        globalWriteIndex: Int? = nil
    ) -> [Float] {
        guard triggerEnabled, applyTrigger else {
            triggerState.reset()
            return snapshotLatest(from: ring, writeIndex: writeIndex, needed: needed)
        }

        let searchCount = min(max(needed, min(needed * 2, triggerSearchMaxSamples)), ring.count)
        let searchWindow = snapshotLatest(from: ring, writeIndex: writeIndex, needed: searchCount)
        let triggerSearchWindow = triggerDetectionSamples(from: searchWindow)
        let effectiveWrite = globalWriteIndex ?? writeIndex
        let searchWindowStartSampleIndex = effectiveWrite - searchCount

        guard let (aligned, _) = alignTriggeredWindow(
            samples: triggerSearchWindow,
            renderSamples: searchWindow,
            conditionedSamples: triggerSearchWindow,
            needed: needed,
            searchWindowStartSampleIndex: searchWindowStartSampleIndex,
            holdoffSamples: triggerHoldoffSamples,
            triggerState: &triggerState
        ) else {
            return snapshotLatest(from: ring, writeIndex: writeIndex, needed: needed)
        }
        return aligned
    }

    private func alignTriggeredWindow(
        samples: [Float],
        renderSamples: [Float]? = nil,
        conditionedSamples: [Float]? = nil,
        needed: Int,
        searchWindowStartSampleIndex: Int,
        holdoffSamples: Int,
        triggerState: inout TriggerLockState
    ) -> ([Float], Int?)? {
        let referenceSamples = renderSamples ?? samples
        let extractionSamples = renderSamples ?? samples
        let conditioningSamples = conditionedSamples ?? samples
        guard referenceSamples.count >= needed, referenceSamples.count >= 3 else { return nil }
        guard extractionSamples.count >= needed, extractionSamples.count == referenceSamples.count else { return nil }
        let threshold = adaptiveTriggerThreshold(for: referenceSamples)
        let preferredAnchor = max(1, min(needed / 5, needed - 2))
        let isRising = triggerPreferRisingPrimaryReference ? true : (triggerDirection == .rising)

        let rmsLevel = rms(referenceSamples)
        let weakSignalFloor = max(abs(triggerThreshold) * 0.8, triggerWeakSignalRMSFloor)
        let estimatedPeriod: Double?
        if rmsLevel >= weakSignalFloor {
            if shouldRefreshTriggerPeriodEstimate(previous: triggerState.estimatedPeriodSamples) {
                let (rawEstimatedPeriod, lowPassEstimatedPeriod) =
                    staggeredFundamentalPeriodCandidates(samples: conditioningSamples, previous: triggerState.estimatedPeriodSamples)
                let measuredPeriod = chooseFundamentalPeriodCandidate(
                    raw: rawEstimatedPeriod,
                    lowPass: lowPassEstimatedPeriod,
                    previous: triggerState.estimatedPeriodSamples,
                    sampleRate: sampleRate
                )
                if let measuredPeriod {
                    estimatedPeriod = Self.stabilizedTriggerPeriod(
                        previous: triggerState.estimatedPeriodSamples,
                        measured: measuredPeriod,
                        maxAcceptedJumpRatio: triggerMaxAcceptedPeriodJumpRatio
                    )
                    triggerState.estimatedPeriodSamples = measuredPeriod
                } else {
                    estimatedPeriod = triggerState.estimatedPeriodSamples
            }
            } else {
                estimatedPeriod = triggerState.estimatedPeriodSamples
        }
        } else {
            estimatedPeriod = triggerState.estimatedPeriodSamples
        }

        var crossings: [(index: Int, slope: Float)] = []
        let hysteresis = max(
            triggerCrossingHysteresisFloor,
            Float(abs(Double(threshold)) * triggerCrossingHysteresisRatio),
            rmsLevel * 0.06
        )
        let lowThreshold = threshold - hysteresis
        let highThreshold = threshold + hysteresis
        var armed = isRising ? (referenceSamples[0] <= lowThreshold) : (referenceSamples[0] >= highThreshold)

        for i in 1..<(referenceSamples.count - 1) {
            let prev = referenceSamples[i - 1]
            let current = referenceSamples[i]
            let slope = current - prev
            let slopePass = isRising ? (slope > 0) : (slope < 0)

            if isRising {
                if current <= lowThreshold { armed = true }
                if armed, slopePass, prev < lowThreshold, current >= highThreshold {
                    crossings.append((i, slope))
                    armed = false
            }
            } else {
                if current >= highThreshold { armed = true }
                if armed, slopePass, prev > highThreshold, current <= lowThreshold {
                    crossings.append((i, slope))
                    armed = false
            }
        }
        }

        // Keep robustness at low-SNR sweep segments: if hysteresis was too strict,
        // fall back to the original single-threshold edge crossing scan.
        if crossings.isEmpty {
            for i in 1..<(samples.count - 1) {
                let slope = referenceSamples[i] - referenceSamples[i - 1]
                let slopePass = isRising ? (slope > 0) : (slope < 0)
                if !slopePass { continue }
                if isRising {
                    if referenceSamples[i - 1] < threshold, referenceSamples[i] >= threshold {
                        crossings.append((i, slope))
                    }
                } else {
                    if referenceSamples[i - 1] > threshold, referenceSamples[i] <= threshold {
                        crossings.append((i, slope))
                    }
            }
        }
        }

        guard !crossings.isEmpty else { return nil }
        crossings = reduceCrossingsForScoring(crossings, estimatedPeriod: estimatedPeriod, triggerState: triggerState, searchWindowStartSampleIndex: searchWindowStartSampleIndex)

        let maxStart = referenceSamples.count - needed
        let validCrossings = crossings.filter { c in
            let s = c.index - preferredAnchor
            return s >= 0 && s <= maxStart
        }
        guard !validCrossings.isEmpty else { return nil }

        let chosenCrossing = chooseBestTriggerCrossing(
            validCrossings,
            samples: referenceSamples,
            referenceSamples: referenceSamples,
            searchWindowStartSampleIndex: searchWindowStartSampleIndex,
            needed: needed,
            holdoffSamples: holdoffSamples,
            preferredAnchor: preferredAnchor,
            estimatedPeriod: estimatedPeriod,
            triggerState: triggerState
        )
        guard let chosenCrossing else { return nil }

        let extractionCrossing = chosenCrossing

        let globalChosenIndex = searchWindowStartSampleIndex + chosenCrossing
        if let period = estimatedPeriod,
           let last = triggerState.lastTriggerSampleIndex,
           period > 1 {
            let phaseErrorRatio = min(abs(Double(globalChosenIndex - last) - period) / max(period, 1.0), 1.0)
            triggerState.phaseErrorRatioEMA =
                triggerState.phaseErrorRatioEMA * (1.0 - triggerPhaseErrorEmaAlpha) +
                phaseErrorRatio * triggerPhaseErrorEmaAlpha
        }
        triggerState.lastTriggerSampleIndex = globalChosenIndex
        let aligned = extractLinearWindow(samples: extractionSamples, crossingIndex: extractionCrossing, preferredAnchor: preferredAnchor, needed: needed)
        let triggerAligned = extractLinearWindow(samples: referenceSamples, crossingIndex: chosenCrossing, preferredAnchor: preferredAnchor, needed: needed)
        if let fingerprint = triggerFingerprint(samples: triggerAligned.0, start: 0, length: triggerAligned.0.count) {
            triggerState.lastTriggerFingerprint = fingerprint
        }
        return aligned
    }

    private func refineRenderCrossingFromConditionedTrigger(
        detectedCrossing: Int,
        renderSamples: [Float],
        estimatedPeriod: Double?,
        triggerState: inout TriggerLockState,
        isRising: Bool
    ) -> Int {
        guard renderSamples.count >= 3 else { return detectedCrossing }

        // If period lock is currently unstable, do not apply refinement to avoid disturbing lock recovery.
        if triggerState.phaseErrorRatioEMA > 0.30 {
            triggerState.conditionedToRenderOffsetEMA *= triggerRenderRefineOffsetDecay
            return detectedCrossing
        }

        let adaptiveThreshold = adaptiveTriggerThreshold(for: renderSamples)
        let renderThreshold: Float = triggerRenderRefinePreferZeroThreshold ? 0.0 : adaptiveThreshold
        let period = estimatedPeriod ?? triggerState.estimatedPeriodSamples ?? 80.0
        let periodBound = Int((period * triggerRenderRefineMaxOffsetRatio).rounded())
        let maxOffset = min(
            max(triggerRenderRefineMinOffsetSamples, periodBound),
            triggerRenderRefineMaxOffsetSamples
        )
        let searchRadius = maxOffset + triggerRenderRefineSearchPadSamples

        let clampedEMA = max(min(triggerState.conditionedToRenderOffsetEMA, Double(maxOffset)), -Double(maxOffset))
        let predicted = Double(detectedCrossing) + clampedEMA
        let lower = max(1, Int(floor(predicted)) - searchRadius)
        let upper = min(renderSamples.count - 1, Int(ceil(predicted)) + searchRadius)
        guard lower < upper else {
            triggerState.conditionedToRenderOffsetEMA *= triggerRenderRefineOffsetDecay
            return detectedCrossing
        }

        var bestIndex: Int?
        var bestScore = -Double.greatestFiniteMagnitude
        var maxAbsSlope: Float = 1e-6

        for i in lower...upper {
            if abs(i - detectedCrossing) > maxOffset { continue }
            let slope = renderSamples[i] - renderSamples[i - 1]
            maxAbsSlope = max(maxAbsSlope, abs(slope))
        }

        for i in lower...upper {
            if abs(i - detectedCrossing) > maxOffset { continue }
            let prev = renderSamples[i - 1]
            let curr = renderSamples[i]
            let slope = curr - prev

            let edgePass: Bool
            if isRising {
                edgePass = (slope > 0) && (prev < renderThreshold) && (curr >= renderThreshold)
            } else {
                edgePass = (slope < 0) && (prev > renderThreshold) && (curr <= renderThreshold)
        }
            if !edgePass { continue }

            let distanceToPredicted = abs(Double(i) - predicted)
            let distanceToDetected = abs(Double(i - detectedCrossing))
            let slopeScore = Double(abs(slope) / maxAbsSlope)
            let score =
                (1.0 - min(distanceToPredicted / Double(max(searchRadius, 1)), 1.0)) +
                0.30 * (1.0 - min(distanceToDetected / Double(max(maxOffset, 1)), 1.0)) +
                0.15 * slopeScore

            if score > bestScore {
                bestScore = score
                bestIndex = i
        }
        }

        // Fallback: if threshold crossing is unavailable, use nearest strong oriented slope.
        if bestIndex == nil {
            for i in lower...upper {
                if abs(i - detectedCrossing) > maxOffset { continue }
                let slope = renderSamples[i] - renderSamples[i - 1]
                if isRising, slope <= 0 { continue }
                if !isRising, slope >= 0 { continue }

                let distanceToPredicted = abs(Double(i) - predicted)
                let distanceToDetected = abs(Double(i - detectedCrossing))
                let slopeScore = Double(abs(slope) / maxAbsSlope)
                let score =
                    0.80 * (1.0 - min(distanceToPredicted / Double(max(searchRadius, 1)), 1.0)) +
                    0.35 * (1.0 - min(distanceToDetected / Double(max(maxOffset, 1)), 1.0)) +
                    0.22 * slopeScore

                if score > bestScore {
                    bestScore = score
                    bestIndex = i
            }
        }
        }

        guard let refined = bestIndex else {
            triggerState.conditionedToRenderOffsetEMA *= triggerRenderRefineOffsetDecay
            return detectedCrossing
        }

        let measuredOffset = Double(refined - detectedCrossing)
        let clampedMeasuredOffset = max(min(measuredOffset, Double(maxOffset)), -Double(maxOffset))
        triggerState.conditionedToRenderOffsetEMA =
            triggerState.conditionedToRenderOffsetEMA * (1.0 - triggerRenderRefineOffsetAlpha) +
            clampedMeasuredOffset * triggerRenderRefineOffsetAlpha

        // Keep tiny dithering from flipping between neighboring crossings.
        if abs(Double(refined) - predicted) <= triggerRenderRefineDeadbandSamples {
            let locked = Int(predicted.rounded())
            return max(1, min(renderSamples.count - 1, locked))
        }
        return refined
    }

    // MARK: - Trigger detection

    private func triggerDetectionSamples(from samples: [Float]) -> [Float] {
        guard triggerSourceMode == .conditioned else { return samples }
        guard !samples.isEmpty else { return samples }

        var conditioned = samples
        var highShelf = BiquadDesign.highShelf(
            sampleRate: sampleRate,
            cutoffHz: triggerConditioningHighShelfHz,
            q: triggerConditioningHighShelfQ,
            gainDb: triggerConditioningHighShelfGainDb
        )
        highShelf.process(&conditioned)
        applyTriggerConditioningLowPass(&conditioned, cutoffHz: triggerConditioningLowPassHz, sampleRate: sampleRate)
        return conditioned
    }

    private func applyTriggerConditioningLowPass(_ samples: inout [Float], cutoffHz: Double, sampleRate: Double) {
        guard !samples.isEmpty else { return }
        var lowPass = IntegerRCCascadeFilter(
            kind: .lowpass,
            sampleRate: sampleRate,
            cutoff: cutoffHz,
            order: triggerConditioningLowPassOrder
        )
        lowPass.process(&samples)
    }

    private func extractLinearWindow(samples: [Float], crossingIndex: Int, preferredAnchor: Int, needed: Int) -> ([Float], Int) {
        var start = crossingIndex - preferredAnchor
        if start < 0 { start = 0 }
        if start + needed > samples.count {
            start = samples.count - needed
        }
        return (Array(samples[start..<(start + needed)]), crossingIndex - start)
    }

    private func adaptiveTriggerThreshold(for samples: [Float]) -> Float {
        let base = abs(triggerThreshold)
        guard !samples.isEmpty else { return base }
        var energy: Double = 0
        for s in samples { energy += Double(s * s) }
        let rms = Float(sqrt(energy / Double(samples.count)))
        return max(base, rms * 0.10)
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var energy: Double = 0
        for s in samples { energy += Double(s * s) }
        return Float(sqrt(energy / Double(samples.count)))
    }

    private func estimateFundamentalPeriod(samples: [Float], previous: Double?) -> Double? {
        guard samples.count >= 64 else { return previous }

        let n = samples.count
        let mean = samples.reduce(0, +) / Float(max(n, 1))
        var centered = [Float](repeating: 0, count: n)
        for i in 0..<n { centered[i] = samples[i] - mean }

        let sr = max(sampleRate, 1)
        let minLagBase = max(4, Int(sr / triggerMaxFundamentalHz))
        let maxLagBase = min(n / 2, Int(sr / triggerMinFundamentalHz))

        let minLag: Int
        let maxLag: Int
        if let previous, previous > 4 {
            let window = max(previous * 0.45, 24.0)
            minLag = max(minLagBase, Int((previous - window).rounded(.down)))
            maxLag = min(maxLagBase, Int((previous + window).rounded(.up)))
        } else {
            minLag = minLagBase
            maxLag = maxLagBase
        }
        guard minLag < maxLag else { return previous }

        var bestLag = -1
        var bestScore = -Double.greatestFiniteMagnitude
        let lagSpan = Double(max(maxLag - minLag, 1))

        for lag in minLag...maxLag {
            var dot: Double = 0
            var e0: Double = 0
            var e1: Double = 0
            let limit = n - lag
            if limit <= 0 { continue }
            for i in 0..<limit {
                let a = Double(centered[i])
                let b = Double(centered[i + lag])
                dot += a * b
                e0 += a * a
                e1 += b * b
        }
            let denom = sqrt(max(e0 * e1, 1e-18))
            let corr = dot / denom
            // Give slightly more preference to longer periods so VVVF fundamentals
            // win over stronger subharmonic/harmonic crossings when the waveform is cleanly periodic.
            let lagBias = 0.75 + 0.25 * (Double(lag - minLag) / lagSpan)
            let score = corr * lagBias
            if score > bestScore {
                bestScore = score
                bestLag = lag
        }
        }

        guard bestLag > 0, bestScore > 0.15 else { return previous }
        let measured = Double(bestLag)
        guard let previous else { return measured }

        // Keep lock stable while still allowing gradual frequency drift.
        let ratio = measured / max(previous, 1)
        if ratio > 0.5 && ratio < 2.0 {
            return previous * 0.82 + measured * 0.18
        }
        return measured
    }

    private var triggerPeriodEstimateCounter: Int = 0
    private let triggerPeriodEstimateStride: Int = 8
    private let triggerPeriodEstimateMaxSamples: Int = 2048

    private func triggerPeriodEstimateStride(for previous: Double?) -> Int {
        guard let previous, previous > 0 else { return 1 }
        let hz = sampleRate / previous
        if hz <= 30 { return 24 }
        if hz <= 60 { return 18 }
        if hz <= 120 { return 12 }
        return triggerPeriodEstimateStride
    }

    private func shouldRefreshTriggerPeriodEstimate(previous: Double?) -> Bool {
        guard previous != nil else { return true }
        triggerPeriodEstimateCounter += 1
        return triggerPeriodEstimateCounter % max(triggerPeriodEstimateStride(for: previous), 1) == 0
    }

    private func estimateFundamentalPeriodDecimated(samples: [Float], previous: Double?) -> Double? {
        let bounded: [Float]
        if samples.count > triggerPeriodEstimateMaxSamples {
            bounded = Array(samples.suffix(triggerPeriodEstimateMaxSamples))
        } else {
            bounded = samples
        }
        return estimateFundamentalPeriod(samples: bounded, previous: previous)
    }

    private func estimateFundamentalPeriodLowPassDecimated(samples: [Float], previous: Double?) -> Double? {
        let bounded: [Float]
        if samples.count > triggerPeriodEstimateMaxSamples {
            bounded = Array(samples.suffix(triggerPeriodEstimateMaxSamples))
        } else {
            bounded = samples
        }
        guard bounded.count >= 64 else { return previous }

        var filtered = bounded
        var lpf = IntegerRCCascadeFilter(
            kind: .lowpass,
            sampleRate: max(sampleRate, 8_000),
            cutoff: triggerAssistLowPassCutoff(previous: previous),
            order: triggerAssistLowPassOrder
        )
        lpf.process(&filtered)
        return estimateFundamentalPeriod(samples: filtered, previous: previous)
    }

    private func staggeredFundamentalPeriodCandidates(samples: [Float], previous: Double?) -> (raw: Double?, lowPass: Double?) {
        // Alternate raw and low-pass estimators to avoid burst CPU every refresh stride.
        let runRawNow = (triggerPeriodEstimatorPhase % 2 == 0)
        triggerPeriodEstimatorPhase = (triggerPeriodEstimatorPhase + 1) % 2

        if runRawNow {
            let raw = estimateFundamentalPeriodDecimated(samples: samples, previous: previous)
            if let raw { triggerLastRawPeriodCandidate = raw }
        } else {
            let lowPass = estimateFundamentalPeriodLowPassDecimated(samples: samples, previous: previous)
            if let lowPass { triggerLastLowPassPeriodCandidate = lowPass }
        }

        return (triggerLastRawPeriodCandidate, triggerLastLowPassPeriodCandidate)
    }

    private func triggerAssistLowPassCutoff(previous: Double?) -> Double {
        guard let previous, previous > 0 else { return triggerAssistLowPassCutoffHz }
        let previousHz = sampleRate / previous
        let adaptive = max(90.0, min(triggerAssistLowPassCutoffHz, previousHz * 4.0))
        if previousHz <= triggerLowFrequencyPreferenceHz {
            return min(adaptive, 180.0)
        }
        return adaptive
    }

    private func chooseFundamentalPeriodCandidate(raw: Double?, lowPass: Double?, previous: Double?, sampleRate: Double) -> Double? {
        let raw = raw.flatMap { $0.isFinite ? $0 : nil }
        let lowPass = lowPass.flatMap { $0.isFinite ? $0 : nil }

        switch (raw, lowPass) {
        case let (r?, l?):
            guard let previous, previous > 0 else {
                return l
        }

            let rawDrift = abs(r - previous) / max(previous, 1.0)
            let lowPassDrift = abs(l - previous) / max(previous, 1.0)

            if lowPassDrift <= rawDrift + 0.03 { return l }
            if rawDrift + 0.15 < lowPassDrift { return r }
            return l
        case let (r?, nil):
            return r
        case let (nil, l?):
            return l
        default:
            return previous
        }
    }

    private func chooseBestTriggerCrossing(
        _ crossings: [(index: Int, slope: Float)],
        samples: [Float],
        referenceSamples: [Float],
        searchWindowStartSampleIndex: Int,
        needed: Int,
        holdoffSamples: Int,
        preferredAnchor: Int,
        estimatedPeriod: Double?,
        triggerState: TriggerLockState
    ) -> Int? {
        struct ScoredCrossing {
            let index: Int
            let score: Double
            let predictionErrorRatio: Double
        }

        let predictionContext: (predictedLocal: Double, predictedGlobal: Double, period: Double, closestIndex: Int?)? = {
            guard let period = estimatedPeriod,
                  let last = triggerState.lastTriggerSampleIndex,
                  period > 1 else {
                return nil
        }

            let predictedLocal = (Double(last) + period) - Double(searchWindowStartSampleIndex)
            let neighborhood = max(period * triggerPredictionNeighborhoodRatio, 2.0)
            let filtered = crossings.filter { abs(Double($0.index) - predictedLocal) <= neighborhood }
            let scoped = filtered.isEmpty ? crossings : filtered
            let closestIndex = scoped.min { lhs, rhs in
                abs(Double(lhs.index) - predictedLocal) < abs(Double(rhs.index) - predictedLocal)
            }?.index
            return (predictedLocal, Double(last) + period, period, closestIndex)
        }()

        let scopedCrossings: [(index: Int, slope: Float)] = {
            guard let predictionContext else { return crossings }
            let neighborhood = max(predictionContext.period * triggerPredictionNeighborhoodRatio, 2.0)
            let filtered = crossings.filter { abs(Double($0.index) - predictionContext.predictedLocal) <= neighborhood }
            return filtered.isEmpty ? crossings : filtered
        }()

        let phaseLockedCrossings: [(index: Int, slope: Float)] = {
            guard let period = estimatedPeriod,
                  let last = triggerState.lastTriggerSampleIndex,
                  period > 1 else {
                return scopedCrossings
        }

            let minDelta = period * (1.0 - triggerMaxPredictionErrorRatio)
            let maxDelta = period * (1.0 + triggerMaxPredictionErrorRatio)
            let filtered = scopedCrossings.filter { crossing in
                let globalIndex = searchWindowStartSampleIndex + crossing.index
                let delta = Double(globalIndex - last)
                return delta >= minDelta && delta <= maxDelta
        }
            return filtered.isEmpty ? scopedCrossings : filtered
        }()

        let maxAbsSlope = max(phaseLockedCrossings.map { abs($0.slope) }.max() ?? 0, 1e-7)
        let anchorRange = Double(max(1, samples.count - preferredAnchor))
        var scored: [ScoredCrossing] = []
        scored.reserveCapacity(phaseLockedCrossings.count)

        for crossing in phaseLockedCrossings {
            let globalIndex = searchWindowStartSampleIndex + crossing.index
            if holdoffSamples > 0,
               let last = triggerState.lastTriggerSampleIndex,
               (globalIndex - last) < holdoffSamples {
                continue
        }

            let slopeScore = Double(abs(crossing.slope) / maxAbsSlope)
            let anchorScore = 1.0 - min(abs(Double(crossing.index - preferredAnchor)) / anchorRange, 1.0)
            let edgeConsistencyScore = localEdgeConsistencyScore(at: crossing.index, samples: samples, rising: triggerDirection == .rising)
            let referenceEdgeConsistencyScore = localEdgeConsistencyScore(at: crossing.index, samples: referenceSamples, rising: true)

            var predictionScore = 0.0
            var predictionErrorRatio = 1.0
            var halfCycleAliasPenalty = 0.0
            var phaseContinuityScore = 0.0
            if let period = estimatedPeriod,
               let last = triggerState.lastTriggerSampleIndex,
               period > 1 {
                let delta = Double(globalIndex - last)
                let predicted = Double(last) + period
                let error = abs(Double(globalIndex) - predicted)
                let sigma = max(period * 0.35, 1.0)
                predictionScore = exp(-(error * error) / (2.0 * sigma * sigma))
                predictionErrorRatio = min(error / max(period, 1.0), 2.0)

                let halfPeriod = period * 0.5
                let halfCycleError = abs(delta - halfPeriod)
                let halfCycleTolerance = max(period * triggerHalfCycleAliasToleranceRatio, 1.0)
                if halfCycleError <= halfCycleTolerance {
                    let closeness = 1.0 - min(halfCycleError / halfCycleTolerance, 1.0)
                    halfCycleAliasPenalty = triggerHalfCycleAliasPenalty * closeness
            }

                let emaScaledSigma = max(period * max(0.06, triggerState.phaseErrorRatioEMA * 0.8), 1.0)
                phaseContinuityScore = exp(-(error * error) / (2.0 * emaScaledSigma * emaScaledSigma))
        }

            let symmetryScore = halfWaveSymmetryScore(
                at: crossing.index,
                samples: samples,
                estimatedPeriod: estimatedPeriod
            )

            let historyScore = triggerHistoryScore(
                at: crossing.index,
                samples: samples,
                needed: needed,
                preferredAnchor: preferredAnchor,
                triggerState: triggerState
            )

            let combined =
                triggerSlopeWeight * slopeScore +
                triggerPredictionWeight * predictionScore +
                triggerSymmetryWeight * symmetryScore +
                triggerHistoryWeight * historyScore +
                triggerEdgeConsistencyWeight * edgeConsistencyScore +
                triggerReferenceEdgeConsistencyWeight * referenceEdgeConsistencyScore +
                0.10 * anchorScore +
                0.08 * phaseContinuityScore -
                halfCycleAliasPenalty

            scored.append(ScoredCrossing(index: crossing.index, score: combined, predictionErrorRatio: predictionErrorRatio))
        }

        guard !scored.isEmpty else {
            return predictionContext?.closestIndex ?? phaseLockedCrossings.last?.index
        }

        scored.sort { lhs, rhs in
            if lhs.score == rhs.score {
                return lhs.predictionErrorRatio < rhs.predictionErrorRatio
        }
            return lhs.score > rhs.score
        }

        let best = scored[0]
        let second = scored.count > 1 ? scored[1] : nil

        if let predictionContext,
           let predictedIndex = predictionContext.closestIndex,
           let predictedCandidate = scored.first(where: { $0.index == predictedIndex }) {
            let scoreGap = best.score - (second?.score ?? -Double.greatestFiniteMagnitude)
            let isAmbiguous = scoreGap < triggerAmbiguousScoreMargin || best.score < triggerMinimumConfidenceForAcceptance
            let predictionClearlyBetter = (best.predictionErrorRatio - predictedCandidate.predictionErrorRatio) > 0.08
            let scorePenaltyForSticking = best.score - predictedCandidate.score

            // For half-wave-symmetric PWM patterns, score ties are common; keep phase continuity unless a candidate is clearly better.
            if isAmbiguous,
               predictionClearlyBetter,
               scorePenaltyForSticking < triggerPhaseStickinessMargin {
                return predictedCandidate.index
        }
        }

        if best.score >= triggerMinimumConfidenceForAcceptance {
            return best.index
        }

        if let predictionContext,
           let predictedIndex = predictionContext.closestIndex,
           (second != nil ? (best.score - second!.score) : .greatestFiniteMagnitude) < triggerMinimumConfidenceMargin {
            return predictedIndex
        }
        return best.index
    }

    private func reduceCrossingsForScoring(
        _ crossings: [(index: Int, slope: Float)],
        estimatedPeriod: Double?,
        triggerState: TriggerLockState,
        searchWindowStartSampleIndex: Int
    ) -> [(index: Int, slope: Float)] {
        guard crossings.count > triggerMaxCrossingsToScore else { return crossings }

        // If we have a stable period estimate, prefer candidates in the next full-cycle phase window.
        if let period = estimatedPeriod,
           let last = triggerState.lastTriggerSampleIndex,
           period > 1 {
            let minDelta = period * (1.0 - triggerMaxPredictionErrorRatio)
            let maxDelta = period * (1.0 + triggerMaxPredictionErrorRatio)
            let phaseLocked = crossings.filter { crossing in
                let globalIndex = searchWindowStartSampleIndex + crossing.index
                let delta = Double(globalIndex - last)
                return delta >= minDelta && delta <= maxDelta
        }
            if phaseLocked.count >= 4 {
                return compactByStride(phaseLocked, maxCount: triggerMaxCrossingsToScore)
        }
        }

        return compactByStride(crossings, maxCount: triggerMaxCrossingsToScore)
    }

    private func localEdgeConsistencyScore(at crossing: Int, samples: [Float], rising: Bool) -> Double {
        guard samples.count >= 3 else { return 0 }
        let radius = max(1, triggerEdgeConsistencyRadius)
        var before: Double = 0
        var after: Double = 0
        var beforeCount: Double = 0
        var afterCount: Double = 0

        for offset in 1...radius {
            let left = crossing - offset
            if left >= 0 {
                before += Double(samples[left])
                beforeCount += 1
        }
            let right = crossing + offset
            if right < samples.count {
                after += Double(samples[right])
                afterCount += 1
        }
        }

        guard beforeCount > 0, afterCount > 0 else { return 0 }
        let leftMean = before / beforeCount
        let rightMean = after / afterCount
        let delta = rightMean - leftMean
        let orientedDelta = rising ? delta : -delta
        let normalized = orientedDelta / max(abs(leftMean) + abs(rightMean) + 1e-6, 1e-6)
        return max(0, normalized)
    }

    private func triggerHistoryScore(at crossing: Int, samples: [Float], needed: Int, preferredAnchor: Int, triggerState: TriggerLockState) -> Double {
        guard !triggerState.lastTriggerFingerprint.isEmpty else { return 0 }
        let start = max(0, min(crossing - preferredAnchor, samples.count - needed))
        guard let fingerprint = triggerFingerprint(samples: samples, start: start, length: needed) else { return 0 }
        return fingerprintSimilarity(fingerprint, triggerState.lastTriggerFingerprint)
    }

    private func triggerFingerprint(samples: [Float], start: Int, length: Int) -> [Float]? {
        let count = min(triggerHistoryFingerprintSamples, length)
        guard count > 0, start >= 0, length > 0, start + length <= samples.count else { return nil }

        let meanStep = Double(max(length - 1, 1)) / Double(max(count - 1, 1))
        var values: [Double] = []
        values.reserveCapacity(count)

        var mean: Double = 0
        for i in 0..<count {
            let pos = start + min(length - 1, Int((Double(i) * meanStep).rounded()))
            let value = Double(samples[pos])
            values.append(value)
            mean += value
        }
        mean /= Double(count)

        var energy: Double = 0
        var normalized: [Float] = []
        normalized.reserveCapacity(count)
        for value in values {
            let centered = value - mean
            energy += centered * centered
            normalized.append(Float(centered))
        }

        let norm = sqrt(max(energy, 1e-18))
        guard norm > 0 else { return nil }
        for i in normalized.indices {
            normalized[i] /= Float(norm)
        }
        return normalized
    }

    private func fingerprintSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let count = min(lhs.count, rhs.count)
        guard count > 0 else { return 0 }
        var dot: Double = 0
        for i in 0..<count {
            dot += Double(lhs[i]) * Double(rhs[i])
        }
        return min(max(dot, 0), 1)
    }

    private func compactByStride(_ crossings: [(index: Int, slope: Float)], maxCount: Int) -> [(index: Int, slope: Float)] {
        guard crossings.count > maxCount, maxCount > 0 else { return crossings }
        let stride = max(1, Int(ceil(Double(crossings.count) / Double(maxCount))))
        var out: [(index: Int, slope: Float)] = []
        out.reserveCapacity(maxCount)
        var i = 0
        while i < crossings.count {
            out.append(crossings[i])
            i += stride
        }
        if let last = crossings.last, out.last?.index != last.index {
            out.append(last)
        }
        if out.count > maxCount {
            return Array(out.prefix(maxCount))
        }
        return out
    }

    private func halfWaveSymmetryScore(at crossing: Int, samples: [Float], estimatedPeriod: Double?) -> Double {
        guard let period = estimatedPeriod else { return 0 }
        let half = max(Int(round(period * 0.5)), 1)
        let radius = max(2, min(12, Int(round(period * 0.08))))
        let leftStart = crossing - half - radius
        let rightStart = crossing + half - radius
        guard leftStart >= 0, rightStart >= 0,
              leftStart + radius * 2 < samples.count,
              rightStart + radius * 2 < samples.count else { return 0 }

        var dot: Double = 0
        var e0: Double = 0
        var e1: Double = 0
        for offset in 0..<(radius * 2 + 1) {
            let a = Double(samples[leftStart + offset])
            let b = Double(samples[rightStart + offset])
            dot += a * (-b)
            e0 += a * a
            e1 += b * b
        }

        let denom = sqrt(max(e0 * e1, 1e-18))
        guard denom > 0 else { return 0 }
        return min(max(dot / denom, 0), 1)
    }

    static func stabilizedTriggerPeriod(previous: Double?, measured: Double, maxAcceptedJumpRatio: Double = 0.12) -> Double {
        guard let previous, previous > 0 else { return measured }
        let ratio = measured / previous
        let minRatio = 1.0 - maxAcceptedJumpRatio
        let maxRatio = 1.0 + maxAcceptedJumpRatio
        guard ratio >= minRatio, ratio <= maxRatio else { return previous }
        return previous * 0.82 + measured * 0.18
    }

    static func alignedTriggerWindow(
        samples: [Float],
        enabled: Bool,
        threshold: Float,
        direction: TriggerDirection,
        holdoffSamples: Int,
        previousTriggerIndex: Int? = nil,
        sampleRate: Double = 1000
    ) -> ([Float], Int?) {
        guard enabled else { return (samples, previousTriggerIndex) }
        let manager = AudioEngineManager()
        manager.triggerEnabled = enabled
        manager.triggerThreshold = threshold
        manager.triggerDirection = direction
        manager.triggerHoldoffMs = Double(holdoffSamples)
        manager.sampleRate = sampleRate
        var state = TriggerLockState(lastTriggerSampleIndex: previousTriggerIndex)
        let needed = max(samples.count / 2, 1)
        let result = manager.alignTriggeredWindow(
            samples: samples,
            needed: needed,
            searchWindowStartSampleIndex: 0,
            holdoffSamples: max(holdoffSamples, 1),
            triggerState: &state
        )

        if let (aligned, idx) = result {
            return (aligned, idx)
        }
        return (Array(samples.prefix(needed)), previousTriggerIndex)
    }
}
