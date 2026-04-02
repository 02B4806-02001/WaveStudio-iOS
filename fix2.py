with open("Oscope/AudioEngineManager.swift", "r") as f:
    code = f.read()

count = 0
new_code = []
for line in code.split('\n'):
    new_code.append(line)
    if "os_unfair_lock_unlock(&self.dspLock)" in line and "pushSamples" in code:
        count += 1
        if count == 1 or count == 2:
            new_code.append("""
        // Queue to player node for output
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
        }""")

with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write('\n'.join(new_code))
