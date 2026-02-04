#if false
//
//  AudioEngineManager 2.swift
//  Oscope
//
//  Created by lele li on 2026/1/31.
//


import Foundation
import AVFoundation
import os

/// Audio capture + simple DSP (gain) + monitoring.
///
/// This is a self-contained baseline focused on fixing AirPods(A2DP) monitoring artifacts.
final class AudioEngineManager: ObservableObject {
    // MARK: - Published

    @Published private(set) var isRunning: Bool = false
    @Published var isMonitoring: Bool = false

    @Published var filteredGainDb: Double = 0.0
    @Published var monitorLatencyMs: Double = 120.0 {
        didSet { rebuildMonitorDelayLineLocked() }
    }

    @Published private(set) var audioRouteDebugText: String = ""

    // MARK: - Engine

    private let engineQueue = DispatchQueue(label: "com.st.Oscope.audioEngine")
    private let ringQueue = DispatchQueue(label: "com.st.Oscope.ringQueue", qos: .userInitiated)

    private var engine: AVAudioEngine?
    private var monitorMixer: AVAudioMixerNode?
    private var monitorSourceNode: AVAudioSourceNode?

    // Stable DSP format
    private var processingFormat: AVAudioFormat?
    private var sampleRate: Double = 44_100

    // Monitor delay-line
    private var monitorDelayLine: [Float] = []
    private var monitorDelayWriteIndex: Int = 0

    private var ringLock = os_unfair_lock_s()

    init() {}

    deinit {
        engineQueue.async { [weak self] in self?._stopLocked() }
    }

    // MARK: - Public

    func start() {
        engineQueue.async { [weak self] in self?._startLocked() }
    }

    func stop() {
        engineQueue.async { [weak self] in self?._stopLocked() }
    }

    func toggleMonitoring() {
        DispatchQueue.main.async {
            self.isMonitoring.toggle()
            self.applyMonitoringVolume()
        }
    }

    // MARK: - Start/Stop internals

    private func _startLocked() {
        guard engine == nil else { return }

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
            try configureAudioSession()
        } catch {
            return
        }

        let engine = AVAudioEngine()
        self.engine = engine

        let monitor = AVAudioMixerNode()
        monitor.outputVolume = 0.0
        monitorMixer = monitor
        engine.attach(monitor)

        let input = engine.inputNode
        let inputFmt = input.inputFormat(forBus: 0)
        let outputFmt = engine.outputNode.outputFormat(forBus: 0)

        let routeSR = session.sampleRate
        let procSR = (routeSR > 0 ? routeSR : (inputFmt.sampleRate > 0 ? inputFmt.sampleRate : 44_100))
        sampleRate = procSR

        let pf = AVAudioFormat(standardFormatWithSampleRate: procSR, channels: 1)!
        processingFormat = pf

        rebuildMonitorDelayLineLocked()

        let tapBufferSize: AVAudioFrameCount = 512

        let src = AVAudioSourceNode(format: outputFmt) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            let frames = Int(frameCount)
            if frames <= 0 { return noErr }

            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard !abl.isEmpty else { return noErr }

            os_unfair_lock_lock(&self.ringLock)
            defer { os_unfair_lock_unlock(&self.ringLock) }

            let cap = self.monitorDelayLine.count
            guard cap > 0 else {
                for buf in abl {
                    guard let mData = buf.mData else { continue }
                    let out = mData.bindMemory(to: Float.self, capacity: frames)
                    for i in 0..<frames { out[i] = 0 }
                }
                return noErr
            }

            let sr = max(self.processingFormat?.sampleRate ?? self.sampleRate, 8_000)
            let desiredOffset = max(frames, Int((self.monitorLatencyMs / 1000.0) * sr))

            var start = self.monitorDelayWriteIndex - desiredOffset
            while start < 0 { start += cap }
            if start >= cap { start %= cap }

            if let mData0 = abl[0].mData {
                let out0 = mData0.bindMemory(to: Float.self, capacity: frames)
                var r = start
                for i in 0..<frames {
                    out0[i] = self.monitorDelayLine[r]
                    r += 1
                    if r == cap { r = 0 }
                }
                if abl.count > 1 {
                    for ch in 1..<abl.count {
                        guard let mData = abl[ch].mData else { continue }
                        mData.copyMemory(from: mData0, byteCount: frames * MemoryLayout<Float>.size)
                    }
                }
            }

            return noErr
        }

        monitorSourceNode = src
        engine.attach(src)

        engine.connect(src, to: monitor, format: outputFmt)
        engine.connect(monitor, to: engine.mainMixerNode, format: outputFmt)

        input.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFmt) { [weak self] buffer, _ in
            self?.handleTap(buffer)
        }

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.engine = nil
            return
        }

        DispatchQueue.main.async {
            self.isRunning = true
            self.applyMonitoringVolume()
            self.updateRouteDebugText()
        }
    }

    private func _stopLocked() {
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

        DispatchQueue.main.async {
            self.isRunning = false
            self.isMonitoring = false
        }
    }

    // MARK: - Tap -> DSP -> delay line

    private func handleTap(_ buffer: AVAudioPCMBuffer) {
        // Convert to Float32 mono stable DSP format.
        guard let pf = processingFormat else { return }

        if buffer.format.commonFormat != pf.commonFormat || buffer.format.sampleRate != pf.sampleRate || buffer.format.channelCount != pf.channelCount {
            guard let converter = AVAudioConverter(from: buffer.format, to: pf) else { return }
            let frameCap = AVAudioFrameCount(buffer.frameLength)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: pf, frameCapacity: max(frameCap, 1)) else { return }

            var error: NSError?
            var didProvide = false
            converter.convert(to: outBuf, error: &error) { _, outStatus in
                if didProvide {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvide = true
                outStatus.pointee = .haveData
                return buffer
            }
            if error != nil || outBuf.frameLength == 0 { return }
            handleTapConverted(outBuf)
            return
        }

        handleTapConverted(buffer)
    }

    private func handleTapConverted(_ buffer: AVAudioPCMBuffer) {
        guard let ch0 = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        if n <= 0 { return }

        var samples = [Float](repeating: 0, count: n)
        samples.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: ch0, count: n) }

        let gain = Float(pow(10.0, filteredGainDb / 20.0))

        ringQueue.async { [weak self] in
            guard let self else { return }

            var out = samples
            if gain.isFinite, gain != 1 {
                for i in 0..<out.count { out[i] *= gain }
            }

            self.pushMonitorDelay(out)
        }
    }

    private func pushMonitorDelay(_ samples: [Float]) {
        os_unfair_lock_lock(&ringLock)
        defer { os_unfair_lock_unlock(&ringLock) }

        let cap = monitorDelayLine.count
        guard cap > 0 else { return }

        var w = monitorDelayWriteIndex
        for s in samples {
            monitorDelayLine[w] = s
            w += 1
            if w == cap { w = 0 }
        }
        monitorDelayWriteIndex = w
    }

    private func rebuildMonitorDelayLineLocked() {
        let sr = max(processingFormat?.sampleRate ?? sampleRate, 8_000)
        let targetFrames = max(2048, Int((monitorLatencyMs / 1000.0) * sr))
        let cap = max(4096, min(targetFrames.nextPowerOfTwo * 4, 262_144))

        os_unfair_lock_lock(&ringLock)
        defer { os_unfair_lock_unlock(&ringLock) }

        monitorDelayLine = [Float](repeating: 0, count: cap)
        monitorDelayWriteIndex = 0
    }

    // MARK: - Session

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, options: [.allowBluetoothA2DP])
        try session.setMode(.default)

        // Low latency preference; system clamps on BT.
        do { try session.setPreferredIOBufferDuration(0.005) } catch { /* ignore */ }

        try session.setActive(true)
    }

    private func updateRouteDebugText() {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        let ins = route.inputs.map { "\($0.portType.rawValue)(\($0.portName))" }.joined(separator: ",")
        let outs = route.outputs.map { "\($0.portType.rawValue)(\($0.portName))" }.joined(separator: ",")
        audioRouteDebugText = "IN:[\(ins)] OUT:[\(outs)] SR:\(Int(session.sampleRate))"
    }

    private func applyMonitoringVolume() {
        monitorMixer?.outputVolume = isMonitoring ? 1.0 : 0.0
    }
}
#endif