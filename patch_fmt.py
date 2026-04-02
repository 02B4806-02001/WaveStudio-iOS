with open("Oscope/AudioEngineManager.swift", "r") as f:
    text = f.read()

from_s = "if isExternalInputActive, let player = self.filePlayerNode, let fmt = player.outputFormat(forBus: 0) {"
to_s = """if isExternalInputActive, let player = self.filePlayerNode {
            let fmt = player.outputFormat(forBus: 0)"""

text = text.replace(from_s, to_s)

with open("Oscope/AudioEngineManager.swift", "w") as f:
    f.write(text)
