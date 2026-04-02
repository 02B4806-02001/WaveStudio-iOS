import re
with open("Oscope/OscopeMainView.swift", "r") as f: code = f.read()
code = code.replace("let chunk = source.pullMonoSamples(maxFrames: 4096)", "let chunk = source.pullMonoSamples(maxFrames: 1024)")
with open("Oscope/OscopeMainView.swift", "w") as f: f.write(code)
