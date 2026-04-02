# It makes perfect sense now. I completely discarded `AVAudioPlayerNode`.
# The echo/phasing was 100% caused by `Task.sleep` writing data at a slightly jittery rate relative to AVAudioPlayerNode's extremely strict gapless playback engine. 
# Also, it had TWO audio sources emitting at the same relative time: `monitorSourceNode` and `filePlayerNode`.
# By simply relying on `monitorMixer` (which we used for Microphone loopback), `monNode` seamlessly reads from `filteredRing` perfectly perfectly synced with the on-screen visualization!
# Result: Flawless, native, perfectly aligned audio without double-play/echo effects!
