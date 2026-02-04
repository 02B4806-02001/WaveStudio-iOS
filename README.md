# Oscope

A small SwiftUI + AVAudioEngine playground to:

- Capture audio from the current input (e.g. USB / external mic)
- Apply **post-processing** (gain + optional HPF/LPF)
- Monitor the **processed** signal to the current output route (e.g. AirPods A2DP)
- Record the processed signal to a WAV file

## Notes about AirPods / Bluetooth

iOS has routing constraints:

- **A2DP** is high quality but output-focused. In many setups, you can still record from an external wired/USB mic while outputting to AirPods.
- If iOS switches to **HFP/HSP** (hands-free), audio quality and format may change.

This implementation tries to keep monitoring stable by:

- Converting input to a fixed `Float32` mono processing format
- Using a post-DSP **delay line** for monitoring (avoids “jump reading” artifacts)

## Files

- `Oscope/AudioEngineManager.swift`: AVAudioSession + AVAudioEngine + monitoring + recording
- `Oscope/DSP/Biquad.swift`: simple biquad filters (HPF/LPF)
- `Oscope/MainView.swift`: basic UI controls

## Troubleshooting

If you hear “robot/warble/weird noise” on AirPods:

- Increase `Monitor safety latency` to ~200–300ms
- Check the route text to ensure output is `bluetoothA2DP`
- If output format is not Float32 on your device route, we’ll need to add an output converter.
