import re

file_path = "Oscope/OscopeMainView.swift"
with open(file_path, "r") as f:
    code = f.read()

# Revert the pacing loop
old_loop = """                    // Throttle the import so the hardware buffer always stays healthy without overruns
                    while !Task.isCancelled && !audio.isReadyForExternalSamples(frameCount: chunk.count) {
                        try? await Task.sleep(nanoseconds: 5_000_000)
                    }
                    
                    audio.feedExternalSamples(chunk)
                    
                    let state = source.playbackState"""

new_loop = """                    audio.feedExternalSamples(chunk)
                    
                    totalFramesExtracted += UInt64(chunk.count)
                    let expectedElapsedNanos = (totalFramesExtracted * 1_000_000_000) / UInt64(source.outputSampleRate)
                    let actualElapsedNanos = DispatchTime.now().uptimeNanoseconds - startTime
                    
                    if expectedElapsedNanos > actualElapsedNanos {
                        try? await Task.sleep(nanoseconds: expectedElapsedNanos - actualElapsedNanos)
                    }

                    let state = source.playbackState"""

if old_loop in code:
    code = code.replace(old_loop, new_loop)
else:
    print("WARNING: Could not find old loop block.")

with open(file_path, "w") as f:
    f.write(code)
