# Second: The double sound? Is AudioFileInputSource ALSO reading via AVPlayer/AudioPlayer? Yes I checked it does not.
# Is monitorMixer unmuted because I didn't save?
# Wait! In _applyMonitoringStateIfNeeded
# `monitor.outputVolume = (isMonitoring && !isExternalInputActive) ? 1.0 : 0.0`
# So if isExternalInputActive = true, it is 0.0.
# So monitoring shouldn't echo.
# But wait, could the ECHO come from `filePlayerNode` AND the device's actual ambient echo?
# No. "now it sounds like it has an echo or two audio playing at different phases"
# This perfectly describes ONE audio playing slightly FASTER or SLOWER than the other, or one audio being duplicated in the buffer queue.
# If the Task.sleep loop drifted, it might overlap or repeat.
# BUT we schedule buffer gaplessly.
# When we schedule buffer onto AVAudioPlayerNode, we MUST NOT play overlapping buffers. AVAudioPlayerNode plays a sequence gaplessly. There is no echo from itself.
# Is there ANOTHER audio player outputting?
# Is `AVAudioPlayer` in RecordingListView active?
# No, you just press "Import File", it plays.
# Wait! Does `OscopeMainView` ever call `startImportedAudioPlayback` TWICE so two tasks are running?
# `importedAudioPlaybackTask?.cancel()`
# `importedAudioPlaybackTask = nil`
# If we do this, the old task CONTINUES until `!Task.isCancelled` evaluates to false.
# But it cancels immediately.

# Wait! Does `AVAudioPlayerNode` retain the old scheduled buffers?
# YES!! When a new audio is imported, we call `play()`. BUT WE DON'T FLUSH `filePlayerNode` queue!!
# So the old audio buffers keep playing, PLUS the new audio buffers start appending! NO, they play sequentially.
# Wait, `filePlayerNode.stop()` flushes the queue.
# I never called `filePlayerNode.stop()`. I called `.pause()`!
# In `isExternalInputActive` didSet, `else { filePlayerNode?.pause() }`.
# When I start a new playback, `isExternalInputActive` goes false, then true.
# The queue is NOT flushed.
# So if you import an audio, then import another audio, the old audio's remaining buffers are STILL in the filePlayerNode's queue, and the new audio appends to it! Wait, that just delays the new audio. It doesn't play them at the SAME TIME.

# Then what is playing AT THE SAME TIME??
# Look at `AudioFileInputSource`. 
# It reads using `AVAssetReader`.
# Does `downmixToMono` have a bug?
# If the file has 2 channels. `downmixToMono` averages them. No echo there.
# What if it's the `resampleIfNeeded`? Linear interpolation doesn't echo.

# Look at `AudioEngineManager` again.
