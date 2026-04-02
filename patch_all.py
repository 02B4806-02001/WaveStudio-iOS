import re

with open("Oscope/AudioEngineManager.swift", "r") as f:
    text = f.read()

# 1. Add isExternalInputActive and filePlayerNode
t1_from = """    private static let filteredGainSnapRange: ClosedRange<Double> = 0.9...1.1

    // MARK: - Debug / route visibility"""
t1_to = """    private static let filteredGainSnapRange: ClosedRange<Double> = 0.9...1.1

    // External playback
    @Published var isExternalInputActive: Bool = false {
        didSet {
            engineQueue.async { [weak self] in
                guard let self else { return }
                if self.isExternalInputActive {
                    self.monitorMixer?.outputVolume = 0.0
                    self.filePlayerNode?.play()
                } else {
                    self._applyMonitoringStateIfNeeded()
                    self.filePlayerNode?.pause()
                }
            }
        }
    }
    private var filePlayerNode: AVAudioPlayerNode?

    // MARK: - Debug / route visibility"""

# 2. Add to _startLocked
t2_from = """        engine.attach(monitor)

        let input = engine.inputNode"""
t2_to = """        engine.attach(monitor)

        let filePlayer = AVAudioPlayerNode()
        self.filePlayerNode = filePlayer
        engine.attach(filePlayer)

        let input = engine.inputNode"""

t3_from = """        scheduleEQUpdate(resetState: true)

        if rawRing.isEmpty {"""
t3_to = """        scheduleEQUpdate(resetState: true)

        engine.connect(filePlayer, to: engine.mainMixerNode, format: processingFormat)

        if rawRing.isEmpty {"""

# 3. handleInputBuffer bypass
t4_from = """    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let ch0 = buffer.floatChannelData?[0] else { return }"""
t4_to = """    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer) {
        if isExternalInputActive { return }
        guard let ch0 = buffer.floatChannelData?[0] else { return }"""

# 4. output to player node in injectSamplesThroughDSP
t5_from = """        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)

        os_unfair_lock_unlock(&self.dspLock)

        if self.isRecording { self.writeFilteredSamplesAsync(out) }
        self.emitFilteredSamples(out)
    }"""
t5_to = """        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)

        os_unfair_lock_unlock(&self.dspLock)

        if isExternalInputActive, let player = self.filePlayerNode, let fmt = player.outputFormat(forBus: 0) {
            if let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(out.count)) {
                pcm.frameLength = AVAudioFrameCount(out.count)
                if let ch = pcm.floatChannelData?[0] {
                    out.withUnsafeBufferPointer { ptr in
                        ch.update(from: ptr.baseAddress!, count: out.count)
                    }
                }
                player.scheduleBuffer(pcm)
                if !player.isPlaying { player.play() }
            }
        }

        if self.isRecording { self.writeFilteredSamplesAsync(out) }
        self.emitFilteredSamples(out)
    }"""

text = text.replace(t1_from, t1_to)
text = text.replace(t2_from, t2_to)
text = text.replace(t3_from, t3_to)
text = text.replace(t4_from, t4_to)
text = text.replace(t5_from, t5_to)

with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write(text)
print("done")
