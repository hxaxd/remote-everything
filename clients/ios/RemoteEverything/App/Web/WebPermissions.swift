import AVFoundation
import WebKit

enum WebPermissions {
    static func requestMedia(_ type: WKMediaCaptureType, completion: @escaping (Bool) -> Void) {
        let needed: [AVMediaType]
        switch type {
        case .camera: needed = [.video]
        case .microphone: needed = [.audio]
        case .cameraAndMicrophone: needed = [.video, .audio]
        @unknown default: completion(false); return
        }
        let group = DispatchGroup()
        for media in needed where AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
            group.enter()
            AVCaptureDevice.requestAccess(for: media) { _ in group.leave() }
        }
        group.notify(queue: .main) {
            completion(needed.allSatisfy { AVCaptureDevice.authorizationStatus(for: $0) == .authorized })
        }
    }
}
