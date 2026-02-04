import Foundation
import AVFoundation
import os

final class AudioEngineManager: ObservableObject {
    // Published state for UI
    @Published private(set) var isRunning: Bool = false

    // MARK: - Debug / route visibility

    @Published private(set) var audioRouteDebugText: String = ""
    @Published private(set) var tapDebugText: String = ""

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

    @Published var eqEnabled: Bool = false { didSet { rebuildEQAsync(resetState: true) } }
    @Published var eqBands: [EQBand] = AudioEngineManager.defaultEQBands() { didSet { rebuildEQAsync(resetState: false) } }

    @Published private(set) var eqResponseFrequenciesHz: [Double] = []
    @Published private(set) var eqResponseMagnitudes: [Double] = []

    // MARK: - EQ DSP state (must only be touched on ringQueue)
    private var eq: ParametricEQ?

    @Published var isWaveformPaused: Bool = false
    @Published var isMonitoring: Bool = false
    @Published var isRecording: Bool = false

    @Published private(set) var rawWaveform: [Float] = []
    @Published private(set) var filteredWaveform: [Float] = []

    // UI parameters
    @Published var windowMs: Double = 30.0
    @Published var ampScale: Double = 1.0
    @Published var filteredAmpScale: Double = 1.0

    @Published var filteredGainDb: Double = 0.0
    @Published var filteredGainSliderValue: Double = 0.0 {
        didSet { filteredGainDb = Self.filteredGainDbFromSlider(filteredGainSliderValue) }
    }

    // MARK: - Filter parameters (wired into DSP)

    // Using a dirty-flag pattern to update DSP parameters on the audio thread helps avoid
    // flooding the dispatch queue with update blocks when sliders are dragged rapidly.

    /// Low-pass enable switch.
    @Published var lowPassEnabled: Bool = false { didSet { updateFilterParams() } }
    /// High-pass enable switch.
    @Published var highPassEnabled: Bool = false { didSet { updateFilterParams() } }

    /// Integer order (0...8 suggested) for low-pass.
    @Published var lowPassOrder: Int = 1 { didSet { updateFilterParams() } }
    /// Integer order (0...8 suggested) for high-pass.
    @Published var highPassOrder: Int = 1 { didSet { updateFilterParams() } }

    /// Cutoff for low-pass.
    @Published var lowPassCutoffHz: Double = 15_000 { didSet { updateFilterParams() } }
    /// Cutoff for high-pass.
    @Published var highPassCutoffHz: Double = 20 { didSet { updateFilterParams() } }
    
    /// Additional cutoffs for stages 2..N of the high-pass filter.
    @Published var highPassExtraCutoffs: [Double] = Array(repeating: 20.0, count: 8) { didSet { updateFilterParams() } }
    
    /// Additional cutoffs for stages 2..N of the low-pass filter.
    @Published var lowPassExtraCutoffs: [Double] = Array(repeating: 25000.0, count: 8) { didSet { updateFilterParams() } }

    private struct FilterParams {
        var lpEnabled: Bool = false
        var lpOrder: Int = 1
        var lpCutoffs: [Double] = [] // Changed from single double to array

        var hpEnabled: Bool = false
        var hpOrder: Int = 1
        var hpCutoffs: [Double] = [] 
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
        var lpCs = [lowPassCutoffHz]
        lpCs.append(contentsOf: lowPassExtraCutoffs)
        
        pendingParams = FilterParams(
            lpEnabled: lowPassEnabled,
            lpOrder: lowPassOrder,
            lpCutoffs: lpCs,
            hpEnabled: highPassEnabled,
            hpOrder: highPassOrder,
            hpCutoffs: hpCs
        )
        pendingParamsDirty = true
        os_unfair_lock_unlock(&paramLock)
    }

    // Internals
    private let engineQueue = DispatchQueue(label: "com.st.Oscope.audioEngine")
    private var engine: AVAudioEngine?

    private var uiTimer: DispatchSourceTimer?
    private let uiQueue = DispatchQueue(label: "com.st.Oscope.uiWaveformTimer", qos: .userInitiated)
    private let uiPublishInterval: Double = 1.0 / 20.0

    private var sampleRate: Double = 44100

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

    /// Monitoring latency in milliseconds, used to read slightly behind the write head.
    /// This prevents underruns (which typically sound like periodic clicks/warbles).
    @Published var monitorLatencyMs: Double = 40.0

    private let ringQueue = DispatchQueue(label: "com.st.Oscope.ringQueue", qos: .userInitiated)

    // MARK: - Filter DSP state (protected by dspLock)

    /// Filter processing lock to protect DSP state during audio callback
    private var dspLock = os_unfair_lock()

    /// Stored and updated under dspLock
    private var lowPassFilter: IntegerRCCascadeFilter?
    /// Stored and updated under dspLock
    private var highPassFilter: IntegerRCCascadeFilter?

    // Monitor node
    private var monitorMixer: AVAudioMixerNode?

    // Recording
    struct RecordingItem: Identifiable, Equatable {
        let id: UUID
        let url: URL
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
    private var recordingFormat: AVAudioFormat?

    init() {
        recordQueue.setSpecific(key: Self.recordQueueKey, value: ())
    }

    deinit {
        engineQueue.async { [weak self] in self?._stopLocked(resetPublishedState: false) }
    }

    // MARK: - Start / Stop

    func start() {
        engineQueue.async { [weak self] in self?._startLocked() }
    }

    func stop() {
        engineQueue.async { [weak self] in self?._stopLocked(resetPublishedState: true) }
    }

    private func _startLocked() {
        guard engine == nil else { return }

        // Request permission if needed and configure session
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            break
        case .undetermined:
            session.requestRecordPermission { [weak self] ok in
                guard let self else { return }
                if ok { self.engineQueue.async { self._startLocked() } }
            }
            return
        case .denied:
            return
        @unknown default:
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
        let processingFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

        // Use a smaller buffer to reduce latency.
        // 256 frames @ 48kHz is ~5ms.
        let tapBufferSize: AVAudioFrameCount = 256

        recordingFormat = processingFormat

        // Rebuild filter/EQ now that sampleRate is known
        updateFilterParams()
        rebuildEQAsync(resetState: true)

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

            let latencyFrames = max(0, Int((self.monitorLatencyMs / 1000.0) * self.sampleRate))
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
        guard let ch0 = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        if n <= 0 { return }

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
                
                // Update DSP objects safely
                os_unfair_lock_lock(&self.dspLock)
                self.applyFilterParams(p)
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

        // apply gain first
        if gain.isFinite, gain != 1.0 {
            for i in 0..<out.count { out[i] *= gain }
        }

        // HP -> LP -> EQ
        if self.highPassEnabled, var hp = self.highPassFilter {
            hp.process(&out)
            self.highPassFilter = hp
        }
        if self.lowPassEnabled, var lp = self.lowPassFilter {
            lp.process(&out)
            self.lowPassFilter = lp
        }

        if self.eqEnabled, var eq = self.eq {
            eq.process(&out)
            self.eq = eq
        }
        
        // 3. Filtered capture
        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)
        
        os_unfair_lock_unlock(&self.dspLock)

        // Recording should write the filtered (post-gain, post-filter if enabled) signal
        if self.isRecording { self.writeFilteredSamplesAsync(out) }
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
        let t = DispatchSource.makeTimerSource(queue: uiQueue)
        t.schedule(deadline: .now(), repeating: uiPublishInterval)
        t.setEventHandler { [weak self] in self?.publishWaveforms() }
        uiTimer = t
        t.resume()
    }

    private func stopUITimer() { uiTimer?.cancel(); uiTimer = nil }

    private func publishWaveforms() {
        if isWaveformPaused { return }
        let needed = samplesForCurrentWindow
        let columns = 480

        let (rawSamples, filSamples): ([Float], [Float]) = {
            os_unfair_lock_lock(&ringLock)
            defer { os_unfair_lock_unlock(&ringLock) }
            return (
                snapshotLatest(from: rawRing, writeIndex: rawWriteIndex, needed: needed),
                snapshotLatest(from: filteredRing, writeIndex: filteredWriteIndex, needed: needed)
            )
        }()

        let rawEnv = makeAverageEnvelope(samples: rawSamples, columns: columns)
        let filEnv = makeAverageEnvelope(samples: filSamples, columns: columns)

        DispatchQueue.main.async {
            self.rawWaveform = rawEnv
            self.filteredWaveform = filEnv
        }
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
        for i in 0..<cols {
            let s = (i * n) / cols
            let e = max(((i + 1) * n) / cols, s + 1)
            var sum: Float = 0
            var cnt = 0
            for j in s..<min(e, n) { sum += samples[j]; cnt += 1 }
            let avg: Float = cnt > 0 ? (sum / Float(cnt)) : 0
            env[i*2] = avg; env[i*2+1] = avg
        }
        return env
    }

    // MARK: - Reset helpers
    func resetAmpScale() { ampScale = 1.0 }
    func resetFilteredAmpScale() { filteredAmpScale = 1.0 }
    func resetFilteredGainDb() { filteredGainSliderValue = 0.0; filteredGainDb = 0.0 }

    // MARK: - Gain mapping
    private static func filteredGainDbFromSlider(_ v: Double) -> Double {
        let x = min(max(v, 0.0), 1.0)
        let exponent = 1.6
        return 40.0 * pow(x, exponent)
    }

    // MARK: - Header actions
    func toggleWaveformPaused() { isWaveformPaused.toggle() }
    func toggleMonitoring() { isMonitoring.toggle(); _applyMonitoringStateIfNeeded() }
    private func _applyMonitoringStateIfNeeded() { guard let monitor = monitorMixer else { return }; monitor.outputVolume = isMonitoring ? 1.0 : 0.0 }

    // MARK: - Recording pipeline
    func toggleRecording() { if isRecording { stopRecordingInternal(async: true) } else { startRecording() } }

    private func startRecording() {
        guard isRunning else { return }
        DispatchQueue.main.async { self.isRecording = true }
        recordQueue.async { [weak self] in
            guard let self else { return }
            if self.recordingFormat == nil { self.recordingFormat = AVAudioFormat(standardFormatWithSampleRate: self.sampleRate, channels: 1) }
            let url = Self.makeNewRecordingURL()
            let settings: [String: Any] = [ AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: self.sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000 ]
            do { self.recordingFile = try AVAudioFile(forWriting: url, settings: settings) } catch { self.recordingFile = nil; DispatchQueue.main.async { self.isRecording = false } }
        }
    }

    private func stopRecordingInternal(async: Bool) {
        let block = { [weak self] in
            guard let self else { return }
            self.recordingFile = nil
            DispatchQueue.main.async { self.isRecording = false }
            self.reloadRecordingsFromDisk()
        }
        if async { recordQueue.async(execute: block) } else {
            if DispatchQueue.getSpecific(key: Self.recordQueueKey) != nil { block() } else { recordQueue.sync(execute: block) }
        }
    }

    private func writeFilteredSamplesAsync(_ samples: [Float]) {
        recordQueue.async { [weak self] in
            guard let self else { return }
            guard let file = self.recordingFile, let fmt = self.recordingFormat else { return }
            let frameCount = AVAudioFrameCount(samples.count)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frameCount) else { return }
            buf.frameLength = frameCount
            if let dst = buf.floatChannelData?[0] { dst.update(from: samples, count: samples.count) }
            do { try file.write(from: buf) } catch { self.recordingFile = nil; DispatchQueue.main.async { self.isRecording = false } }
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

    func reloadRecordingsFromDisk() {
        let fm = FileManager.default
        let recDir = Self.recordingsDirectory()
        let delDir = Self.recentlyDeletedDirectory()
        let recURLs = (try? fm.contentsOfDirectory(at: recDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        let delURLs = (try? fm.contentsOfDirectory(at: delDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        func makeItem(url: URL) -> RecordingItem? {
            guard url.pathExtension.lowercased() == "m4a" else { return nil }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            let asset = AVURLAsset(url: url)
            let seconds = CMTimeGetSeconds(asset.duration)
            let dur = seconds.isFinite ? seconds : 0
            return RecordingItem(id: UUID(), url: url, createdAt: created, durationSeconds: dur)
        }
        let recItems = recURLs.compactMap { makeItem(url: $0) }.sorted { $0.createdAt > $1.createdAt }
        let delItems = delURLs.compactMap { makeItem(url: $0) }.sorted { $0.createdAt > $1.createdAt }
        DispatchQueue.main.async { self.recordings = recItems; self.recentlyDeleted = delItems }
    }

    func deleteRecording(_ item: RecordingItem) { try? move(item, to: Self.recentlyDeletedDirectory()); reloadRecordingsFromDisk() }

    /// Batch-delete: moves all to Recently Deleted.
    func deleteRecordings(_ items: [RecordingItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            try? move(item, to: Self.recentlyDeletedDirectory())
        }
        reloadRecordingsFromDisk()
    }

    func permanentlyDeleteRecording(_ item: RecordingItem) { try? FileManager.default.removeItem(at: item.url); reloadRecordingsFromDisk() }
    func restoreRecording(_ item: RecordingItem) { try? move(item, to: Self.recordingsDirectory()); reloadRecordingsFromDisk() }
    func renameRecording(_ item: RecordingItem, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let dst = item.url.deletingLastPathComponent().appendingPathComponent(trimmed).appendingPathExtension("m4a")
        try FileManager.default.moveItem(at: item.url, to: dst)
        reloadRecordingsFromDisk()
    }

    private func move(_ item: RecordingItem, to dir: URL) throws {
        let fm = FileManager.default
        let dst = dir.appendingPathComponent(item.url.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.moveItem(at: item.url, to: dst)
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

    // MARK: - Filter rebuild

    /// Rebuilds integer-order RC filter objects based on current UI parameters.
    /// Must execute on `ringQueue` to keep state consistent.
    private func applyFilterParams(_ p: FilterParams) {
        let sr = max(self.sampleRate, 8_000)

        // --- Low Pass ---
        // Ensure we have at least one cutoff
        let lpCutoffs = p.lpCutoffs.isEmpty ? [15_000.0] : p.lpCutoffs
        let lpOrder = min(max(p.lpOrder, 0), 8)

        // Check if we need to reset state (if order changed, or if enabling from disabled)
        // If just cutoff changed, we don't reset state to avoid clicks.
        let lpReset = (p.lpOrder != appliedParams.lpOrder)

        if p.lpEnabled, lpOrder > 0 {
            if lowPassFilter == nil {
                lowPassFilter = IntegerRCCascadeFilter(kind: .lowpass, sampleRate: sr, cutoffs: lpCutoffs, order: lpOrder)
            } else {
                lowPassFilter?.kind = .lowpass
                lowPassFilter?.sampleRate = sr
                lowPassFilter?.cutoffs = lpCutoffs
                lowPassFilter?.order = lpOrder
                lowPassFilter?.rebuild(resetState: lpReset)
            }
        } else {
            lowPassFilter = nil
        }

        // --- High Pass ---
        // Ensure we have at least one cutoff
        let hpCutoffs = p.hpCutoffs.isEmpty ? [20.0] : p.hpCutoffs
        let hpOrder = min(max(p.hpOrder, 0), 8)
        
        let hpReset = (p.hpOrder != appliedParams.hpOrder)

        if p.hpEnabled, hpOrder > 0 {
            if highPassFilter == nil {
                highPassFilter = IntegerRCCascadeFilter(kind: .highpass, sampleRate: sr, cutoffs: hpCutoffs, order: hpOrder)
            } else {
                highPassFilter?.kind = .highpass
                highPassFilter?.sampleRate = sr
                highPassFilter?.cutoffs = hpCutoffs
                highPassFilter?.order = hpOrder
                highPassFilter?.rebuild(resetState: hpReset)
            }
        } else {
            highPassFilter = nil
        }
        
        // Update history
        appliedParams = p
    }

    // MARK: - EQ rebuild / response

    /// Rebuilds EQ object based on current UI parameters.
    /// Must execute on `ringQueue` to keep state consistent.
    private func rebuildEQAsync(resetState: Bool) {
        ringQueue.async { [weak self] in
            guard let self else { return }

            let sr = max(self.sampleRate, 8_000)

            if self.eqEnabled {
                if self.eq == nil {
                    self.eq = ParametricEQ(sampleRate: sr, bands: self.eqBands)
                } else {
                    self.eq?.sampleRate = sr
                    self.eq?.bands = self.eqBands
                    self.eq?.rebuild(resetState: resetState)
                }
            } else {
                self.eq = nil
            }

            // Update frequency response curve (always compute, but show disabled state in UI via opacity).
            let freqs = Self.defaultEQResponseFrequencies()
            let mags: [Double]
            if self.eqEnabled {
                // Use a temporary EQ instance so we don't disturb real-time filter state.
                var tmp = ParametricEQ(sampleRate: sr, bands: self.eqBands)
                mags = tmp.magnitudeResponse(frequenciesHz: freqs)
            } else {
                mags = Array(repeating: 1.0, count: freqs.count)
            }

            DispatchQueue.main.async {
                self.eqResponseFrequenciesHz = freqs
                self.eqResponseMagnitudes = mags
            }
        }
    }

    private static func defaultEQResponseFrequencies() -> [Double] {
        // Log-spaced points from 20 Hz to 20 kHz.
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
            EQBand(type: .lowShelf, frequencyHz: 50, q: 1.0, gainDb: 0.0),
            EQBand(type: .peaking, frequencyHz: 300, q: 1.0, gainDb: 0.0),
            EQBand(type: .peaking, frequencyHz: 1500, q: 1.0, gainDb: 0.0),
            EQBand(type: .highShelf, frequencyHz: 6000, q: 1.0, gainDb: 0.0)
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
        testCycleBuffer = makeOneCycleVVVFBuffer(frequencyHz: 100.0, amplitude: 0.8)
        testCycleReadIndex = 0

        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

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

    private func injectSamplesThroughDSP(_ samples: [Float]) {
        let gain = Float(pow(10.0, filteredGainDb / 20.0))
        ringQueue.async { [weak self] in
            guard let self else { return }

            self.pushSamples(&self.rawRing, &self.rawWriteIndex, samples: samples)

            var out = samples
            if gain.isFinite, gain != 1.0 {
                for i in 0..<out.count { out[i] *= gain }
            }

            if self.highPassEnabled, var hp = self.highPassFilter {
                hp.process(&out)
                self.highPassFilter = hp
            }
            if self.lowPassEnabled, var lp = self.lowPassFilter {
                lp.process(&out)
                self.lowPassFilter = lp
            }

            if self.eqEnabled, var eq = self.eq {
                eq.process(&out)
                self.eq = eq
            }

            self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)

            if self.isRecording { self.writeFilteredSamplesAsync(out) }
        }
    }

    // MARK: - Audio session + routing

    private var audioSessionObserversInstalled = false

    private func configureAudioSessionForRecordAndMonitor() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            options: [
                .allowBluetoothHFP,
                .allowBluetoothA2DP
                // Do NOT include .defaultToSpeaker
            ]
        )
        // Use .videoRecording to avoid "phone-like" processing (band-passing) and prefer A2DP
        // while usually still ignoring the mute switch (since it's a recording category).
        try session.setMode(.videoRecording)
        do { try session.setPreferredIOBufferDuration(0.005) } catch { /* ignore */ }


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
        // Don’t re-configure the session here: that can override the user’s AirPods choice.
        engineQueue.async { [weak self] in
            guard let self else { return }
            self._applyMonitoringStateIfNeeded()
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
            // Keep state; engine may stop delivering buffers.
            break
        case .ended:
            // When interruption ends, we may need to reactivate the session.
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
}