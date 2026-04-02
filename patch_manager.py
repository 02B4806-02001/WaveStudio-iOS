import re

with open("Oscope/AudioEngineManager.swift", "r") as f:
    text = f.read()

new_func = """    func isReadyForExternalSamples(frameCount: Int) -> Bool {
        os_unfair_lock_lock(&ringLock)
        defer { os_unfair_lock_unlock(&ringLock) }
        
        guard monitorReadIndexValid else { return true }
        let cap = filteredRing.count
        guard cap > 0 else { return false }
        
        let distanceToWrite = (filteredWriteIndex - monitorReadIndex + cap) % cap
        let targetAheadFrames = Int(0.15 * sampleRate) // 150ms buffer ahead
        
        return distanceToWrite + frameCount <= targetAheadFrames
    }

    func feedExternalSamples"""

text = text.replace("    func feedExternalSamples", new_func)

with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write(text)
