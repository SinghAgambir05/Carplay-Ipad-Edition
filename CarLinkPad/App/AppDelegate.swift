import UIKit

@UIApplicationMain
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let receiver = ReceiverController()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.tintColor = Theme.cyan
        window.rootViewController = ConnectionViewController(receiver: receiver)
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
