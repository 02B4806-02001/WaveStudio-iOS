#if false
// This file is deprecated. The app uses OscopeMainView.swift.

import SwiftUI
import AVFoundation

struct MainView: View {
    @StateObject private var audio = AudioEngineManager()

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    HStack {
                        Text(audio.isRunning ? "Running" : "Stopped")
                            .foregroundStyle(audio.isRunning ? .green : .secondary)
                        Spacer()
                        Button(audio.isRunning ? "Stop" : "Start") {
                            audio.isRunning ? audio.stop() : audio.start()
                        }
                    }

                    Toggle("Monitor (post-processing)", isOn: $audio.isMonitoring)
                        .disabled(!audio.isRunning)
                        .onChange(of: audio.isMonitoring) { _, _ in
                            audio.applyMonitoringState()
                        }

                    Toggle("Record processed", isOn: $audio.isRecording)
                        .disabled(!audio.isRunning)
                        .onChange(of: audio.isRecording) { _, _ in
                            if audio.isRecording {
                                audio.startRecording()
                            } else {
                                audio.stopRecording()
                            }
                        }

                    Text(audio.routeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Section("Processing") {
                    VStack(alignment: .leading) {
                        Text("Gain: \(audio.gainDb, specifier: "%.1f") dB")
                            .font(.caption)
                        Slider(value: $audio.gainDb, in: -24...24, step: 0.5)
                    }

                    Toggle("High-pass", isOn: $audio.highPassEnabled)
                    if audio.highPassEnabled {
                        VStack(alignment: .leading) {
                            Text("HPF cutoff: \(audio.highPassCutoffHz, specifier: "%.0f") Hz")
                                .font(.caption)
                            Slider(value: $audio.highPassCutoffHz, in: 20...2000, step: 1)
                        }
                    }

                    Toggle("Low-pass", isOn: $audio.lowPassEnabled)
                    if audio.lowPassEnabled {
                        VStack(alignment: .leading) {
                            Text("LPF cutoff: \(audio.lowPassCutoffHz, specifier: "%.0f") Hz")
                                .font(.caption)
                            Slider(value: $audio.lowPassCutoffHz, in: 1000...20000, step: 10)
                        }
                    }

                    VStack(alignment: .leading) {
                        Text("Monitor safety latency: \(audio.monitorLatencyMs, specifier: "%.0f") ms")
                            .font(.caption)
                        Slider(value: $audio.monitorLatencyMs, in: 20...400, step: 5)
                    }
                }

                if !audio.latestRecordingPath.isEmpty {
                    Section("Last recording") {
                        Text(audio.latestRecordingPath)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                }

                Section("Notes") {
                    Text("For AirPods monitoring, iOS may add latency. This app monitors your processed signal (gain + filters), not the system input.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Oscope")
        }
        .onAppear {
            audio.refreshRouteText()
        }
    }
}

#endif