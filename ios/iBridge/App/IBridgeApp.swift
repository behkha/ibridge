import os
import SwiftUI
import UserNotifications

@main
struct IBridgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store: Store
    @State private var central: Central?
    private let firstTab: Int

    init() {
        let store = Store()
        let demo = Demo.scenario()
        if let demo { Demo.apply(demo, to: store) } else { store.load() }
        _store = State(initialValue: store)
        firstTab = demo?.tab ?? 0
        RootView.styleTabBar()
        if demo == nil {
            let c = Central(store: store)
            _central = State(initialValue: c)
            AppDelegate.central = c
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(tab: firstTab)
                .environment(store)
                .environment(\.central, central)
                .background(AppearanceKeeper())
        }
    }
}

private struct CentralKey: EnvironmentKey {
    static let defaultValue: Central? = nil
}

extension EnvironmentValues {
    var central: Central? {
        get { self[CentralKey.self] }
        set { self[CentralKey.self] = newValue }
    }
}

/// Notification actions on an incoming call: Decline, or Text back.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static var central: Central?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let state = application.applicationState == .active ? "active" : application.applicationState == .inactive ? "inactive" : "background"
        let why = (launchOptions ?? [:]).keys.map(\.rawValue).sorted().joined(separator: ",")
        Logger(subsystem: "app.ibridge", category: "link").notice("launched, app state \(state, privacy: .public), options [\(why, privacy: .public)]")
        UNUserNotificationCenter.current().delegate = self
        // Registered here, once the app has launched: from the SwiftUI App init the call category's
        // Decline / Text back buttons were silently missing on a real iPhone.
        if Demo.scenario() == nil { Notify.setUp() }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let call = info["call"] as? String else { return }
        let addr = info["addr"] as? String ?? ""
        await MainActor.run {
            switch response.actionIdentifier {
            case "decline":
                Self.central?.declineCall(call)
            case "reply":
                if let text = (response as? UNTextInputNotificationResponse)?.userText, !text.isEmpty, !addr.isEmpty {
                    Self.central?.declineCall(call)
                    Self.central?.sendText(to: addr, body: text)
                }
            default: break
            }
        }
    }
}
