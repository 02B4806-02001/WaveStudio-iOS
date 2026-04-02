import re

with open("Oscope/AudioEngineManager.swift", "r") as f:
    text = f.read()

# Replace _applyMonitoringStateIfNeeded
old_monitor = """    private func _applyMonitoringStateIfNeeded() { guard let monitor = monitorMixer else { return }; monitor.outputVolume = isMonitoring ? 1.0 : 0.0 }"""
new_monitor = """    private func _applyMonitoringStateIfNeeded() { guard let monitor = monitorMixer else { return }; monitor.outputVolume = (isMonitoring && !isExternalInputActive) ? 1.0 : 0.0 }"""
text = text.replace(old_monitor, new_monitor)

with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write(text)
