import SwiftUI
import UIKit

final class RemoteEverythingAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.shared.mask
    }
}

// One scene owns the polling loops and WebKit data stores.
@main
@MainActor
struct RemoteEverythingApp: App {
    @UIApplicationDelegateAdaptor(RemoteEverythingAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environmentObject(model)
        }
    }
}
