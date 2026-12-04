import LocalAuthentication
import SwiftUI

/// Face ID lock (contract stage 1, feature 11). Off by default. The cover goes up as soon as the scene leaves `.active`
/// (so the app switcher shows nothing); unlocking is needed only after the app went to the background, so a permission
/// dialog or Control Center hides the screen without asking for Face ID again. CallKit and notification actions never wait.
@Observable
@MainActor
final class AppLock {
    private static let key = "lock-enabled"
    /// Read by the widget's snapshot writer: no message text on the Home Screen while the lock is on.
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    private(set) var enabled: Bool
    private(set) var covered: Bool
    /// The prompt for turning the lock on is up: the switch redraws when it ends, also after a cancel.
    private(set) var asking = false
    /// Face ID, Touch ID or none (passcode only). Read once.
    let biometry: LABiometryType
    /// The device has a passcode, so the lock can work at all.
    let available: Bool

    /// The lock cover draws the chosen app icon from it.
    @ObservationIgnored let store: Store
    @ObservationIgnored private let demo: Bool
    @ObservationIgnored private var needsAuth: Bool
    @ObservationIgnored private var authenticating = false
    /// The automatic prompt ran since the last time in the background: a cancelled one is not shown again by itself.
    @ObservationIgnored private var prompted = false

    init(store: Store, demo: Bool) {
        self.store = store
        self.demo = demo
        // A local first: an @Observable class can't read its own property before every one is set.
        let on: Bool
        if demo {
            biometry = .faceID // the Simulator has none; the screenshots show the phone's
            available = true
            on = false
        } else {
            let ctx = LAContext()
            available = ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
            biometry = ctx.biometryType
            on = UserDefaults.standard.bool(forKey: Self.key)
        }
        enabled = on
        needsAuth = on
        covered = on
        store.locked = on
    }

    /// Demo only: the cover, without a prompt.
    func demoCover() { enabled = true; setCovered(true) }

    func phase(_ p: ScenePhase) {
        guard enabled, !demo else { return }
        switch p {
        case .active:
            if !needsAuth { setCovered(false) } else if !prompted { unlock() }
        case .inactive:
            setCovered(true)
        case .background:
            setCovered(true)
            needsAuth = true
            prompted = false
        @unknown default:
            break
        }
    }

    func unlock() {
        guard !authenticating, !demo else { return }
        authenticating = true
        prompted = true
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Unlock iBridge")) { ok, error in
            let noPasscode = (error as? LAError)?.code == .passcodeNotSet
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.authenticating = false
                    // The passcode was removed since: nothing can unlock any more, so the lock goes rather than trapping the app.
                    if noPasscode { self.save(false); return }
                    guard ok else { return } // the cover stays, with its button
                    self.needsAuth = false
                    self.setCovered(false)
                }
            }
        }
    }

    /// Turning it on asks once, so a lock nobody can open is never set.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        guard on else { save(false); return }
        guard !demo else { enabled = true; return }
        asking = true
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Lock iBridge")) { ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.asking = false
                    if ok { self.save(true) }
                }
            }
        }
    }

    private func save(_ on: Bool) {
        enabled = on
        needsAuth = false
        setCovered(false)
        UserDefaults.standard.set(on, forKey: Self.key)
        store.widgetSoon()
    }

    private func setCovered(_ on: Bool) {
        if covered != on { covered = on }
        if store.locked != on { store.locked = on }
    }

    var rowTitle: LocalizedStringKey {
        switch biometry {
        case .faceID: "Lock with Face ID"
        case .touchID: "Lock with Touch ID"
        default: "Lock with passcode"
        }
    }

    var unlockTitle: LocalizedStringKey {
        switch biometry {
        case .faceID: "Unlock with Face ID"
        case .touchID: "Unlock with Touch ID"
        default: "Unlock"
        }
    }
}

/// What the app shows while locked (mockup F4 "Lock, contact and alerts", frame 11).
struct LockCover: View {
    var lock: AppLock

    var body: some View {
        VStack(spacing: 22) {
            AppIconView(icon: lock.store.appIcon, size: 84)
            Text("iBridge is locked").font(.app(28, .bold)).foregroundStyle(Palette.ink)
            if let glyph {
                Image(systemName: glyph).font(.system(size: 58, weight: .light)).foregroundStyle(Palette.accent)
                    .padding(.top, 40)
                    .accessibilityHidden(true)
            }
            Button { lock.unlock() } label: {
                Text(lock.unlockTitle)
                    .font(.app(17, .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 28).frame(height: 50)
                    .background(Palette.accent, in: Capsule())
            }
            .buttonStyle(FilledButtonStyle())
            .padding(.top, glyph == nil ? 40 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.page)
        .ignoresSafeArea()
    }

    private var glyph: String? {
        switch lock.biometry {
        case .faceID: "faceid"
        case .touchID: "touchid"
        default: nil
        }
    }
}

/// An app icon as the home screen shows it, drawn by the same code that renders the icon sets (`IconArt.swift`).
struct AppIconView: View {
    var icon: AppIcon
    var size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Canvas { ctx, s in ctx.withCGContext { icon.draw(in: $0, side: s.width) } }
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay { if icon.colour == .white { shape.strokeBorder(Color(hex: 0xDADEE5), lineWidth: 1) } }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

/// The Settings row. Its own view: stage 2 moves it into the Phone tab's settings page.
struct LockRow: View {
    @Environment(AppLock.self) private var lock

    var body: some View {
        Toggle(isOn: Binding(get: { lock.enabled || lock.asking }, set: { lock.setEnabled($0) })) {
            Text(lock.rowTitle).font(.app(17)).foregroundStyle(Palette.ink)
        }
        .tint(Palette.call)
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 48)
    }
}
