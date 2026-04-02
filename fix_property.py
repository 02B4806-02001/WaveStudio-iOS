import re
with open("Oscope/AudioEngineManager.swift", "r") as f: text = f.read()
text = text.replace("""    @Published var isExternalInputActive: Bool = false {
        didSet {
            engineQueue.async { [weak self] in
                guard let self else { return }
                self._applyMonitoringStateIfNeeded()
            }
        }
    }
        }
    }""", """    @Published var isExternalInputActive: Bool = false {
        didSet {
            engineQueue.async { [weak self] in
                guard let self else { return }
                self._applyMonitoringStateIfNeeded()
            }
        }
    }""")
with open("Oscope/AudioEngineManager.swift", "w") as f: f.write(text)
