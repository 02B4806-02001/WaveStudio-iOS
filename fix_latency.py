import re

file_path = "Oscope/AudioEngineManager.swift"
with open(file_path, "r") as f:
    code = f.read()

# Change monitorLatencyMs calculation for file playback
old_latency = """            let latencyFrames = max(0, Int((self.monitorLatencyMs / 1000.0) * self.sampleRate))"""
new_latency = """            let currentLatencyMs = self.isExternalInputActive ? max(150.0, self.monitorLatencyMs) : self.monitorLatencyMs
            let latencyFrames = max(0, Int((currentLatencyMs / 1000.0) * self.sampleRate))"""

if old_latency in code:
    code = code.replace(old_latency, new_latency)
else:
    print("WARNING: Could not find old latency line.")

with open(file_path, "w") as f:
    f.write(code)
