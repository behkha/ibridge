import AccessorySetupKit
import CoreBluetooth
import os
import UIKit

/// AccessorySetupKit: from iOS 26, only an app whose accessory was set up through it is relaunched after the user
/// swipes it away (Apple TN3115, note 5). A phone paired before keeps its bond and is migrated once, with a system
/// sheet that shows only while iBridge is on screen. CoreBluetooth must not start before that migration ends, or the
/// sheet fails, so [whenCentralAllowed] holds the central until then.
@MainActor
final class Accessories {
    static let shared = Accessories()
    private let log = Logger(subsystem: "app.ibridge", category: "link")
    private var waiting: [() -> Void] = []
    private var allowed = false
    private var peripheral: UUID?
    private var name = "Android"
    private var migrating = false
    private var activated = false
    private var foreground: NSObjectProtocol?
    /// `ASAccessorySession` on iOS 18 and later.
    private var session: AnyObject?

    private var migrated: Bool {
        get { UserDefaults.standard.bool(forKey: "ask-migrated") }
        set { UserDefaults.standard.set(newValue, forKey: "ask-migrated") }
    }

    /// Runs [start] once the central may exist: at once when there is nothing to migrate or it already was.
    func whenCentralAllowed(peripheral: UUID?, name: String?, start: @escaping () -> Void) {
        self.peripheral = peripheral
        if let name { self.name = name }
        guard #available(iOS 18.0, *), (Bundle.main.object(forInfoDictionaryKey: "NSAccessorySetupKitSupports") as? [String])?.contains("Bluetooth") == true else {
            start()
            return
        }
        if migrated || peripheral == nil {
            log.notice("accessories: central now (migrated \(self.migrated, privacy: .public), paired peripheral \(peripheral != nil, privacy: .public))")
            allowed = true
            start()
        } else {
            waiting.append(start)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.allowed, !self.activated else { return }
                self.log.notice("accessories: no answer in 5 s; central without migration")
                self.allow()
            }
        }
        activate()
    }

    private func allow() {
        guard !allowed else { return }
        allowed = true
        let w = waiting
        waiting = []
        w.forEach { $0() }
    }

    @available(iOS 18.0, *)
    private var askSession: ASAccessorySession? { session as? ASAccessorySession }

    private func activate() {
        guard #available(iOS 18.0, *) else { return }
        let s = ASAccessorySession()
        session = s
        s.activate(on: .main) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    @available(iOS 18.0, *)
    private func handle(_ event: ASAccessoryEvent) {
        let ids = askSession?.accessories.map { $0.bluetoothIdentifier?.uuidString.prefix(8) ?? "-" }.joined(separator: ",") ?? ""
        log.notice("accessories: event \(event.eventType.rawValue, privacy: .public), accessories [\(ids, privacy: .public)], error \(String(describing: event.error), privacy: .public)")
        switch event.eventType {
        case .activated:
            activated = true
            log.notice("accessories: paired peripheral \(self.peripheral?.uuidString.prefix(8) ?? "-", privacy: .public)")
            if hasAccessory { migrated = true; allow() } else if !allowed { migrate() }
        case .migrationComplete:
            finish("migration complete")
        case .pickerDidDismiss:
            if migrating { finish("sheet closed") }
        case .invalidated:
            allow()
        default:
            break
        }
    }

    /// Any accessory: iBridge has one phone, and its identifier is the CoreBluetooth one (logged in [handle] to check).
    @available(iOS 18.0, *)
    private var hasAccessory: Bool { askSession?.accessories.isEmpty == false }

    @available(iOS 18.0, *)
    private func migrate() {
        guard let id = peripheral, let s = askSession, !migrating else { return }
        // The sheet cannot show in the background (ASError 550): wait for the app to come to the screen.
        guard UIApplication.shared.applicationState == .active else {
            log.notice("accessories: migration waits for the app on screen")
            if foreground == nil {
                foreground = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if let f = self.foreground { NotificationCenter.default.removeObserver(f) }
                        self.foreground = nil
                        self.migrate()
                    }
                }
            }
            return
        }
        let d = ASDiscoveryDescriptor()
        d.bluetoothServiceUUID = Proto.service
        let item = ASMigrationDisplayItem(name: name, productImage: UIImage(systemName: "candybarphone") ?? UIImage(), descriptor: d)
        item.peripheralIdentifier = id
        migrating = true
        log.notice("accessories: migrating \(id.uuidString.prefix(8), privacy: .public)")
        s.showPicker(for: [item]) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.log.notice("accessories: migration sheet answered, error \(String(describing: error), privacy: .public)")
                if error != nil { self.finish("sheet failed") }
            }
        }
    }

    @available(iOS 18.0, *)
    private func finish(_ why: String) {
        migrating = false
        if hasAccessory || why == "migration complete" { migrated = true }
        log.notice("accessories: \(why, privacy: .public); migrated \(self.migrated, privacy: .public)")
        allow()
    }
}
