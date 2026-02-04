import SwiftUI
import AVKit

/// Minimal output route picker.
///
/// This restores the missing `AudioRoutePicker` used by `OscopeMainView`.
/// It lets the user pick AirPods / speaker / other routes via the system UI.
struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView(frame: .zero)
        v.prioritizesVideoDevices = false
        v.activeTintColor = UIColor.label
        v.tintColor = UIColor.label
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
