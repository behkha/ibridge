import os
import SwiftUI
import UserNotifications

@main
struct IBridgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store: Store
    @State private var central: Central?
    @State private var lock: AppLock
    @Environment(\.scenePhase) private var scenePhase
    private let firstTab: Int

    init() {
        let store = Store()
        let demo = Demo.scenario()
        if let demo { Demo.apply(demo, to: store) } else { store.load() }
        _store = State(initialValue: store)
        let lock = AppLock(store: store, demo: demo != nil)
        if demo?.name == "lock" { lock.demoCover() }
        _lock = State(initialValue: lock)
        AppDelegate.store = store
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
            Group {
                if let shown = Demo.widgetScenario { WidgetDemo(medium: shown == "widget-medium") } else { RootView(tab: firstTab) }
            }
            .environment(store)
            .environment(lock)
            .environment(\.central, central)
            .accessibilityHidden(lock.covered) // VoiceOver must not reach what the cover hides
            .overlay { if lock.covered { LockCover(lock: lock) } }
            .background(AppearanceKeeper())
        }
        .onChange(of: scenePhase, initial: true) { _, p in lock.phase(p) }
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

/// Notification actions: on an incoming call Decline or Text back; on a text Reply, Call back or Mark as read (a tap opens
/// the chat); on a missed call Call back or Text back. None waits for the Face ID lock.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static var central: Central?
    @MainActor static var store: Store?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let state = application.applicationState == .active ? "active" : application.applicationState == .inactive ? "inactive" : "background"
        let why = (launchOptions ?? [:]).keys.map(\.rawValue).sorted().joined(separator: ",")
        Logger(subsystem: "app.ibridge", category: "link").notice("launched, app state \(state, privacy: .public), options [\(why, privacy: .public)]")
        UNUserNotificationCenter.current().delegate = self
        // Registered here, once the app has launched: from the SwiftUI App init the call category's
        // Decline / Text back buttons were silently missing on a real iPhone.
        if Demo.scenario() == nil {
            Notify.setUp()
            // iOS keeps the chosen icon; an unknown name (none should exist) shows as the standard one.
            MainActor.assumeIsolated { Self.store?.appIcon = AppIcon(setName: application.alternateIconName) ?? .standard }
        }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let info = content.userInfo
        let action = response.actionIdentifier
        let raw = (response as? UNTextInputNotificationResponse)?.userText ?? ""
        let typed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let call = info["call"] as? String {
            let addr = info["addr"] as? String ?? ""
            await MainActor.run {
                switch action {
                case "decline":
                    Self.central?.declineCall(call)
                case "reply":
                    if !raw.isEmpty, !addr.isEmpty {
                        Self.central?.declineCall(call)
                        Self.central?.sendText(to: addr, body: raw)
                    }
                default: break
                }
            }
            return
        }
        if info["phone"] != nil { // the left-behind alert
            await MainActor.run { Self.store?.request = .phone }
            return
        }
        guard let addr = info["addr"] as? String, !addr.isEmpty else { return }
        let sim = (info["sim"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let thread = info["thread"] as? String
        let isText = content.categoryIdentifier.hasPrefix(Notify.textCategory)
        await MainActor.run {
            switch action {
            case "text.reply", "missed.text":
                guard !typed.isEmpty else { return }
                Self.central?.sendText(to: addr, body: typed, sim: sim) // through the outbox: waits there while out of reach
                if let thread { Self.store?.markRead(thread: thread) }
                Self.holdForLink()
            case "text.read":
                if let thread { Self.store?.markRead(thread: thread) }
                Self.holdForLink()
            case "callback":
                Self.callBack(addr, sim: sim)
            case UNNotificationDefaultActionIdentifier:
                Self.store?.request = isText ? .chat(addr) : .calls
            default: break
            }
        }
    }

    /// A few seconds of background time, so what an action queued leaves over Bluetooth before iOS suspends the app.
    @MainActor private static func holdForLink() {
        let app = UIApplication.shared
        let id = app.beginBackgroundTask(expirationHandler: nil) // iOS gives ~30 s; 5 are used
        guard id != .invalid else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { app.endBackgroundTask(id) } }
    }

    /// The app has just come to the front: the link may need a moment. Waits up to 10 s, then says why there is no call.
    @MainActor private static func callBack(_ addr: String, sim: Int?, tries: Int = 20) {
        guard let store, let central else { return }
        if store.canCall { central.calls.dial(addr, sim: sim); return }
        guard tries > 0, store.callsReady else {
            // Calls stopped being relayed since the notification came: say so; otherwise the link never came back.
            store.alert = store.callsReady || store.peer == nil
                ? String(localized: "Couldn’t call. \(Fmt.isolate(store.peerName)) is out of reach.")
                : String(localized: "Calls ring on the \(Fmt.isolate(store.peerName))")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { callBack(addr, sim: sim, tries: tries - 1) } }
    }
}
