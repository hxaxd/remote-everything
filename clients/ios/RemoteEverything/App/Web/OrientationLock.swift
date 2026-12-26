import UIKit

// iOS applies orientation at scene level. Update both the supported mask and the active scene.
final class OrientationLock {
    static let shared = OrientationLock()

    private(set) var mask: UIInterfaceOrientationMask = .all
    private var restoreMask: UIInterfaceOrientationMask?

    func apply(_ orientation: WebOrientation) {
        if restoreMask == nil { restoreMask = physicalMask() }
        let mask = OrientationLock.mask(for: orientation)
        self.mask = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }

    func release() {
        mask = .all
        let saved = restoreMask
        restoreMask = nil
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let target = physicalMask() != .all ? physicalMask() : (saved ?? .all)
        if target != .all {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: target))
        }
    }

    private func physicalMask() -> UIInterfaceOrientationMask {
        switch UIDevice.current.orientation {
        case .portrait, .portraitUpsideDown: return .portrait
        case .landscapeLeft, .landscapeRight: return .landscape
        default: return .all
        }
    }

    static func mask(for orientation: WebOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .system: return .all
        case .portrait: return .portrait
        case .landscape: return .landscape
        }
    }
}
