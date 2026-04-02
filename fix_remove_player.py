import re

with open("Oscope/AudioEngineManager.swift", "r") as f:
    text = f.read()

text = text.replace("    private var filePlayerNode: AVAudioPlayerNode?", "")

text = re.sub(
    r"""    @Published var isExternalInputActive: Bool = false \{.*?\}\s*\}""",
    """    @Published var isExternalInputActive: Bool = false {
        didSet {
            engineQueue.async { [weak self] in
                guard let self else { return }
                self._applyMonitoringStateIfNeeded()
            }
        }
    }""",
    text,
    flags=re.DOTALL
)

print(re.search(r"isExternalInputActive", text))

# Change monitoring state to play if external input is active
old_monitor = """    private func _applyMonitoringStateIfNeeded() { guard let monitor = monitorMixer else { return }; monitor.outputVolume = (isMonitoring && !isExternalInputActive) ? 1.0 : 0.0 }"""
new_monitor = """    private func _applyMonitoringStateIfNeeded() { guard let monitor = monitorMixer else { return }; monitor.outputVolume = (isMonitoring || isExternalInputActive) ? 1.0 : 0.0 }"""
text = text.replace(old_monitor, new_monitor)

# Remove attaching filePlayerNode
t2_old = """        let filePlayer = AVAudioPlayerNode()
        self.filePlayerNode = filePlayer
        engine.attach(filePlayer)

        let input = engine.inputNode"""
t2_new = """        let input = engine.inputNode"""
text = text.replace(t2_old, t2_new)

# Remove connecting filePlayerNode
t3_old = """        engine.connect(monNode, to: monitor, format: processingFormat)
        engine.connect(monitor, to: engine.mainMixerNode, format: processingFormat)
        engine.connect(filePlayer, to: engine.mainMixerNode, format: processingFormat)"""
t3_new = """        engine.connect(monNode, to: monitor, format: processingFormat)
        engine.connect(monitor, to: engine.mainMixerNode, format: processingFormat)"""
text = text.replace(t3_old, t3_new)

# Remove scheduling in injectSamplesThroughDSP
t4_old = """        if isExternalInputActive, let player = self.filePlayerNode {
            let fmt = player.outputFormat(forBus: 0)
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

        if self.isRecording { self.writeFilteredSamplesAsync(out) }"""
t4_new = """        if self.isRecording { self.writeFilteredSamplesAsync(out) }"""
text = text.replace(t4_old, t4_new)

with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write(text)
