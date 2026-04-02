import Foundation

with open("Oscope/AudioEngineManager.swift", "r") as f:
    code = f.read()

before = """        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)
        
        os_unfair_lock_unlock(&self.dspLock)"""

after = """        self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)
        
        os_unfair_lock_unlock(&self.dspLock)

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
        }"""

code = code.replace(before, after)
with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write(code)
