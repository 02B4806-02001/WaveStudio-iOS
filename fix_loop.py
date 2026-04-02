import re

with open("Oscope/OscopeMainView.swift", "r") as f:
    text = f.read()

pattern = r"""                await MainActor\.run \{\n                    importedAudioDurationSeconds = source\.totalDurationSeconds\n                    isImportedAudioPlaying = true\n                    audio\.isExternalInputActive = true\n                \}\n.*?let state = source\.playbackState"""

replacement = """                await MainActor.run {
                    importedAudioDurationSeconds = source.totalDurationSeconds
                    isImportedAudioPlaying = true
                    audio.isExternalInputActive = true
                }

                let startTime = DispatchTime.now().uptimeNanoseconds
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

new_text = re.sub(pattern, replacement, text, flags=re.DOTALL)
if new_text != text:
    print("Replaced loop successfully.")
else:
    print("Failed to replace loop.")

with open("Oscope/OscopeMainView.swift", "w") as f:
    f.write(new_text)
