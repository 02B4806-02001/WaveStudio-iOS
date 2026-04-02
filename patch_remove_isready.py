import re

file_path = "Oscope/AudioEngineManager.swift"
with open(file_path, "r") as f:
    code = f.read()

# Remove isReadyForExternalSamples
new_func = """    func isReadyForExternalSamples(frameCount: Int) -> Bool {
        os_unfair_lock_lock(&ringLock)
        defer { os_unfair_lock_unlock(&ringLock) }
        
        guard monitorReadIndexValid else { return true }
        let cap = filteredRing.count
        guard cap > 0 else { return false }
        
        let distanceToWrite = (filteredWriteIndex - monitorReadIndex + cap) % cap
        let targetAheadFrames = Int(0.08 * sampleRate) // 80ms buffer ahead
        
        return distanceToWrite + frameCount <= targetAheadFrames
    }

    func feedExternalSamples"""

if new_func in code:
    code = code.replace(new_func, "    func feedExternalSamples")
else:
    print("WARNING: Could not find `isReadyForExternalSamples`.")

with open(file_path, "w") as f:
    f.write(code)
