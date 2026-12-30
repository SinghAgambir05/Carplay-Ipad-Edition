// SPDX-License-Identifier: GPL-3.0-or-later
// iOS 12 lifecycle: a plain UIWindow, no UIScene/SceneDelegate (which need iOS 13).
import UIKit

@UIApplicationMain
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = ReceiverViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
