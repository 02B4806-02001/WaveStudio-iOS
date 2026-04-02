# Why does the user hear two audios playing at different phases DURING ONE FILE PLAYBACK?
# "now it sounds like it has an echo or two audio playing at different phases"
# This is a classic symptom of the SAME audio stream being played out of TWO outputs with a slight delay!
# Output 1: `filePlayerNode` connected to `mainMixerNode`.
# Output 2: Is the audio coming out of the device speaker through some other native player?
# NO, we proved there is no other native player (e.g. AVAudioPlayer or AVPlayer).
# Output 2: Is it `monitorMixer` connected to `mainMixerNode`? BUT it's muted with `outputVolume = 0.0`. Wait, what if it's NOT 0.0?
# When `monitor.outputVolume = (isMonitoring && !isExternalInputActive) ? 1.0 : 0.0`
# If we set it inside `engineQueue.async`, is that fast enough?
# Output 2 could be the `AVAudioEngine`'s native echo, if `monNode` reads the audio from `filteredRing` while `isMultiRoute` or `Bluetooth` route causes latency difference.
# BUT wait! Does the `monitorMixer` `outputVolume` really MUTE the audio entirely?
# Yes, `AVAudioMixerNode` volume 0 perfectly mutes it.
# Is it possible that the microphone input is capturing the speaker output, creating an Acoustic Echo?
# Yes! Acoustic feedback loop! If the device speaker plays the audio, and the device mic picks it up, it will go through DSP and be recorded/visualized, and IF monitoring was on before, it would echo... but wait, `handleInputBuffer` skips mic capture when `isExternalInputActive` is true:
# `if isExternalInputActive { return }`
# So the microphone buffer is dropped INSTANTLY.

# What else?
# Wait... What if `AudioFileInputSource`'s fallback using `AVAudioFile.read` does not generate echo, BUT the primary method `AVAssetReader` DOES?
# `AVAssetReader` extracts samples at EXACTLY the recorded media time.
# But wait! We pass `chunk` to `audio.feedExternalSamples`...
# What if `filePlayerNode` doesn't have an echo, but the chunk size is wrong for Stereo files???
# Ah!!! `downmixToMono` function!!!!
# `let floatPointer = dataPointer.withMemoryRebound(to: Float.self, capacity: totalFloatCount) { $0 }`
# `let interleaved = Array(UnsafeBufferPointer(start: floatPointer, count: totalFloatCount))`
# `let mono = downmixToMono(interleavedSamples: interleaved, channels: sourceChannelCount)`
# If `sourceChannelCount` is 2. `totalFloatCount = 8192`. `frameCount = 4096`.
# `downmixToMono` correctly averages `L` and `R`.
# Wait, are we ABSOLUTELY SURE `floatPointer` is FLOAT?
# In Apple's `AVAssetReader`, `AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false`.
# This is explicitly 32-bit interleaved float data.
# BUT what if the stereo signal in the file is ALREADY out of phase? No.

# What about the resampling?
# `resampleIfNeeded` does a linear stretch. If we resample, it sounds pitch shifted, not "echoed phases".

# Wait... Look at `injectSamplesThroughDSP`:
# ```
#         self.pushSamples(&self.rawRing, &self.rawWriteIndex, samples: samples)
#         var out = samples
#         // ... apply DSP ...
#         self.pushSamples(&self.filteredRing, &self.filteredWriteIndex, samples: out)
#         
#         os_unfair_lock_unlock(&self.dspLock)
# 
#         if isExternalInputActive, let player = self.filePlayerNode {
#             let fmt = player.outputFormat(forBus: 0)
#             if let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(out.count)) {
# ```
# Could it be that the audio is played from `filePlayerNode` AND ALSO being played from somewhere else?
# Is the `monitorMixer` truly at 0.0?
# Yes, because `_applyMonitoringStateIfNeeded` is called.

# What if `OscopeMainView` calls `audio.feedExternalSamples` BUT THEN `OscopeMainView` does something else?
# No.

# Could `OscopeMainView` be using a `.delay`? No.
# Could the `AVAudioPlayerNode` queue the audio, but the delay between `mainMixerNode` and device output causes a "phase" issue?
# "like an echo or two audio playing at different phases"
# This might happen if `AVAudioPlayerNode` is outputting, and `monitorMixer` IS ALSO OUTPUTTING the same audio, but `monitorSourceNode` has a delay (due to reading from ring buffer `monitorLatencyMs`), and therefore they are out of phase.
# WHY WOULD `monitorMixer` BE OUTPUTTING?
# If `monitor.outputVolume = (isMonitoring && !isExternalInputActive) ? 1.0 : 0.0`.
# Is `!isExternalInputActive` reliable?
# Yes, `isExternalInputActive` is set to `true` when import starts.
# What if `monitorMixer.outputVolume` is updated asynchronously after the import has already pushed samples? The first few chunks could echo.
# But the user says "Now it sounds like it has an echo", implying it continues playing like an echo.
# This means `monitorMixer` might NOT be perfectly muted, or there is ANOTHER output path.
# Does `engine` have ANOTHER path?
# filePlayerNode is connected:
`engine.connect(filePlayer, to: engine.mainMixerNode, format: processingFormat)`
# `mainMixerNode` outputs to `outputNode`.

# WAIT! When `engine.start()` is called, iOS `AVAudioEngine` handles standard nodes.
# Is `AVAudioEngine` also playing `AVAssetReader`? NO, reader does not play.
# Let's inspect the file itself. Some audio files have L/R channels out of phase, and when downmixed to Mono, they sound phasey?
# No, "now it sounds like it has an echo or two audio playing at different phases" means the CHANGE introduced it.
# Before my change, the imported file played via ONLY the screen (no speaker output). The user requested to "convert to audio and output to speaker".
# Wait. Did I add `filePlayerNode`?
# The user originally said: "Now it plays audio, but sounds like an echo." Oh! Before this request, the user's issue was "The audio plays all at once (in 1 second)." I fixed that by adding `Task.sleep` to pace the extraction. I also added `AVAudioPlayerNode` to output the audio.
# AND THEN the next prompt was: "Now it's microphone and file mixing together and stuttering. In file mode it shouldn't record mic".
# I FIXED THAT by adding `if isExternalInputActive { return }` in input buffer handling. I also changed `filePlayerNode` connection slightly.
# AND NOW the user says: "Now it sounds like it has an echo or two audio playing at different phases".

# Wait. When the microphone is turned off by `if isExternalInputActive { return }`, the microphone tap returns early. But wait...
# DOES THE MICROPHONE AUTOMATICALLY PLAY TO THE OUTPUT NODE?
# No, the tap bypassed the DSP but what if the microphone node IS CONNECTED TO THE MAIN MIXER?
# Let's look at `input.installTap`. The `input` node itself is NOT connected to anything. We only attached a tap.
# But wait! I see:
# `configureAudioSessionForRecordAndMonitor` sets `.playAndRecord` category.
# If `.playAndRecord` is active, does iOS automatically route the mic to the speaker? Only if `VoiceProcessingIO` or something is on, or if `monitorSourceNode` plays it.
# In `AudioEngineManager` `_startLocked`:
# `engine.connect(monNode, to: monitor, format: processingFormat)`
# `engine.connect(monitor, to: engine.mainMixerNode, format: processingFormat)`
# `engine.connect(filePlayer, to: engine.mainMixerNode, format: processingFormat)`
# No direct connection of input node to output.

# Let's think about `AVAudioPlayerNode` and `Task.sleep`.
# If `Task` loop extracts 4096 frames and sleeps:
# `Task.sleep(nanoseconds: expectedElapsedNanos - actualElapsedNanos)`
# The player receives 4096 frames.
# Are we feeding the SAME audio chunk multiple times?
# Let's look at `OscopeMainView.swift`:
```swift
                while !Task.isCancelled, let chunk = source.pullMonoSamples(maxFrames: 4096) {
                    if chunk.isEmpty {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        continue
                    }
                    audio.feedExternalSamples(chunk)
```
# `audio.feedExternalSamples(chunk)` calls `injectSamplesThroughDSP(chunk)`.
# `injectSamplesThroughDSP` pushes chunk to `rawRing`.
# Applies filters: `out = chunk`. `hp.process(&out)`. `lp.process(&out)`. `applyEQIfNeeded(to: &out)`.
# Pushes `out` to `filteredRing`.
# THEN it schedules `out` to `filePlayerNode`:
```swift
        if isExternalInputActive, let player = self.filePlayerNode {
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
```
# If this is perfectly gapless, it just appends buffers and `AVAudioPlayerNode` plays them continuously.
# Where could the ECHO come from?

# Wait! `scheduleBuffer` schedules multiple buffers gaplessly.
# BUT what if the `Task.sleep` is SLOWER than the play rate?
# If `Task.sleep` sleeps for EXACTLY the duration, but there is thread context switch overhead, the loop runs slightly slower than real-time.
# So `AVAudioPlayerNode` finishes buffer A, pauses, and then buffer B arrives and is scheduled.
# Since it pauses and resumes continuously (or stutters), it might sound exactly like "different phases" or horrible stuttering / echoing.
# To prevent this, when playing streams on `AVAudioPlayerNode`, you should NOT use `Task.sleep` at all!!
# You should just fill the player queue, and wait for the buffer consumer to finish!
# But wait, if we remove `Task.sleep`, `totalFramesExtracted` calculation runs at CPU speed!
# If it runs at CPU speed, it pushes all minutes of audio instantly into `filteredRing` and `AVAudioPlayerNode`'s queue!
# For `AVAudioPlayerNode`, pushing an entire minute of PCM buffers into memory will consume RAM but work perfectly gaplessly (no echo or stutter).
# BUT, what about the UI waveform? `filteredRing` is a ring buffer! If you push 1 minute of audio instantly into `filteredRing` (`ringCapacity` is 262,144 frames = 5 seconds), it wraps around and overwrites itself instantly!
# So the UI waveform will jump instantly to the end of the file in 1 second!
# That's why we added `Task.sleep` in the first place!! To keep the UI playhead and waveform rolling at 1x speed.

# If `Task.sleep` causes `AVAudioPlayerNode` to stutter, is there a better way?
# YES. Do NOT use `filePlayerNode`.
# INSTEAD, just enable `monitorMixer`!
# `monitorMixer` ALREADY plays the content of `filteredRing` continuously!
# Look at `monitorSourceNode`!
# `monNode` is an `AVAudioSourceNode` that reads from `filteredRing` inside the normal audio render thread!
# It perfectly paces the output to `mainMixerNode` at hardware realtime rate, pulling from `filteredRing`!
# If `monitorMixer` is un-muted, it will exactly play whatever is traversing `filteredRing`.
# By pacing the import via `Task.sleep`, `filteredRing` gets newly written data just behind the `monNode`'s read head (actually `monitorLatencyMs = 40.0` leaves a 40ms cushion).
# Wait. If `monNode` plays from `filteredRing`, and we pace the data precisely ... `monNode` will play it gaplessly too, as long as `Task.sleep` keeps the write head ahead of the read head.
# AND NO EXTRA `filePlayerNode` is needed!
# By using both `filePlayerNode` AND `monNode` (if I failed to mute `monNode` perfectly, or if `Task.sleep` and `AVAudioPlayerNode` drift against `monNode`), it causes an echo!

# I see it now!!
# If I muted `monitorMixer`, `monNode` produces silence. Then `filePlayerNode` outputs audio.
# But because `filePlayerNode` is a SEPARATE node, its timing is separate from the `monNode` processing.
# BUT wait! What if I UN-MUTE `monitorMixer` (set to 1.0), and DO NOT USE `filePlayerNode`?
# Then the imported audio will be written to `filteredRing`, and `monNode` will automatically play it out through `monitor`!
# This is exactly how monitoring works for the microphone. It will work identically for imported files!
# And because `monNode` reads locally from the ring buffer, any slight jitter in `Task.sleep` is obscured by the 40ms `monitorLatencyMs` ring buffer cushion.

# Let's verify this.
# If I use `monitorMixer` instead of `filePlayerNode`:
# 1. `audio.feedExternalSamples` injects to `rawRing`, DSP, then `filteredRing`.
# 2. `monitorSourceNode` reads from `filteredRing` behind `filteredWriteIndex` by 40ms.
# 3. `monitorMixer` volume = 1.0, so the `monNode` output goes to speakers.
# This will be perfectly synchronized with the waveform UI, because both UI and speaker use the same ring buffer!

# Let's review if `Task.sleep` can cause stutter.
# `Task.sleep` operates on `expectedElapsedNanos > actualElapsedNanos`. It sleeps until the theoretical frame time.
# Because the OS scheduling isn't perfect, it might wake up a few ms late.
# But `monNode` has a 40ms latency cushion. As long as the `Task.sleep` jitter is < 40ms, `monNode` will safely read the data before the write head wraps over it.
# Wait, if `Task.sleep` is slow, `writeIndex` might fall BEHIND `readIndex`?
# If `writeIndex` is behind, `monNode` will read `0`.
# "now it sounds like it has an echo or two audio playing at different phases"
# This happens perfectly if BOTH `monitorMixer` and `filePlayerNode` were outputting audio!
# Wait! Did I mute `monitorMixer` when `isExternalInputActive` is true?
# `monitor.outputVolume = (isMonitoring && !isExternalInputActive) ? 1.0 : 0.0`
# So `monitorMixer` is muted!
# Wait, if it IS muted, why the user heard TWO audios?
# Ah - is `task` loop faster or slower?
# The user may be hearing `filePlayerNode` queue being chopped, OR I failed to completely mute `monitorSourceNode`.
# Wait, the `Oscope` UI has a "Monitoring" toggle. But if I forced it to 0.0, the user couldn't enable it.

# Let's remove `filePlayerNode` entirely and just configure `isExternalInputActive` to UNMUTE `monitorMixer` automatically!
# That way, imported audio effortlessly uses the exact same `monNode` path!
# When `isExternalInputActive` is true, we SET `monitorMixer.outputVolume = 1.0`!
# Wait, what if the user doesn't want to monitor the audio while importing?
# Usually, when you import audio, you DO want to hear it playing.
# Let's make `isExternalInputActive` turn ON monitoring implicitly, or just set its volume to 1.0.

# Let's cleanly remove `filePlayerNode` since it was a hacky approach.
# In `AudioEngineManager`:
