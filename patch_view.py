import re

with open("Oscope/OscopeMainView.swift", "r") as f:
    text = f.read()

old_loop = """                let startTime = DispatchTime.now().uptimeNanoseconds
                var totalFramesExtracted: UInt64 = 0

                while !Task.isCancelled, let chunk = source.pullMonoSamples(maxFrames: 4096) {
                    if chunk.isEmpty {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        continue
                    }
                    audio.feedExternalSamples(chunk)
                    
                    totalFramesExtracted += UInt64(chunk.count)
                    let expectedElapsedNanos = (totalFramesExtracted * 1_000_000_000) / UInt64(source.outputSampleRate)
                    let actualElapsedNanos = DispatchTime.now().uptimeNanoseconds - startTime
                    
                    if expectedElapsedNanos > actualElapsedNanos {
                        try? await Task.sleep(nanoseconds: expectedElapsedNanos - actualElapsedNanos)
                    }

                    let state = source.playbackState"""

new_loop = """                while !Task.isCancelled, let chunk = source.pullMonoSamples(maxFrames: 4096) {
                    if chunk.isEmpty {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        continue
                    }
                    
                    // Throttle the import so the hardware buffer always stays healthy without overruns
                    while !Task.isCancelled && !audio.isReadyForExternalSamples(frameCount: chunk.count) {
                        try? await Task.sleep(nanoseconds: 5_000_000)
                    }
                    
                    audio.feedExternalSamples(chunk)
                    
                    let state = source.playbackState"""

text = text.replace(old_loop, new_loop)

with open("Oscope/OscopeMainView.swift", "w") as f:
    f.write(text)
