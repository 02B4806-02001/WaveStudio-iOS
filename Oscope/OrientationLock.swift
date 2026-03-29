import SwiftUI
import UIKit

final class OrientationLock: ObservableObject {
    static let shared = OrientationLock()

    @Published private(set) var currentMask: UIInterfaceOrientationMask = .allButUpsideDown

    private init() {}

    func lockLandscape() {
        currentMask = .landscape
        applyPreferredOrientation(.landscapeRight)
    }

    func unlockDefault() {
        currentMask = .allButUpsideDown
        applyPreferredOrientation(.portrait)
    }

    private func applyPreferredOrientation(_ orientation: UIInterfaceOrientation) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: currentMask)) { error in
                print("Orientation update failed: \(error)")
            }
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
            UINavigationController.attemptRotationToDeviceOrientation()
        }
    }
}

private extension UIWindowScene {
    var keyWindow: UIWindow? {
        windows.first(where: { $0.isKeyWindow })
    }
}
