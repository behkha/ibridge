import AccessorySetupKit
import CoreBluetooth
import os
import UIKit

/// AccessorySetupKit (iOS 18 and later): the Android phone is set up through Apple's accessory card. From iOS 26, only an
/// app set up that way is relaunched after the user swipes it away (Apple TN3115, note 5). Scans then return only phones on
/// Apple's list. The card fails while a `CBCentralManager` is alive, so [Central] drops its own before [showCard].
/// A phone paired before this is migrated once, with a system sheet that shows only while iBridge is on screen.
@MainActor
final class Accessories {
    static let shared = Accessories()

    enum Answer { case added(UUID?), notFound, closed }
    /// After [remove]: off the list, kept because the user said no to Apple's question, or not done (no session, an error).
    enum Removal { case removed, kept, failed }

    /// iOS 17 has no card: phones are found by a plain scan.
    let supported: Bool = {
        guard #available(iOS 18.0, *) else { return false }
        return (Bundle.main.object(forInfoDictionaryKey: "NSAccessorySetupKitSupports") as? [String])?.contains("Bluetooth") == true
    }()

    /// The user took the phone off Apple's list in the iPhone's Settings.
    var onRemoved: (() -> Void)?

    private let log = Logger(subsystem: "app.ibridge", category: "link")
    /// Makes the central, once it may exist.
    private var central: (() -> Void)?
    /// Waiting for Apple's list, which is empty until the session is active.
    private var waiting: [() -> Void] = []
    private var peripheral: UUID?
    private var name = "Android"
    private var migrating = false
    private var activated = false
    private var waitsForScreen = false
    /// iBridge has a paired phone (its key is in the Keychain, which outlives a reinstall of the app).
    private var hasPeer = false
    /// `ASAccessorySession` on iOS 18 and later.
    private var session: AnyObject?

    private var card: ((Answer) -> Void)?
    private var cardAdded = false
    private var cardID: UUID?
    private var cards = 0
    /// The card's own Bluetooth pairing failed once: the next card leaves it to the first encrypted write.
    private var plain = false
    /// Off the list, or on the way: their `accessoryRemoved` is no news, and a list that still has them is old.
    private var removed: Set<UUID> = []

    /// A phone is on Apple's list. Kept, so a relaunch in the background makes the central at once, as restoration needs.
    private var known: Bool {
        get { UserDefaults.standard.bool(forKey: "ask-migrated") }
        set { UserDefaults.standard.set(newValue, forKey: "ask-migrated") }
    }

    /// Runs [central] once it may exist: at once with a phone on Apple's list, after the migration, or never before a pairing.
    func start(peripheral: UUID?, name: String?, central: @escaping () -> Void) {
        guard supported else { central(); return }
        self.peripheral = peripheral
        hasPeer = name != nil
        if let name { self.name = name }
        self.central = central
        if known {
            log.notice("accessories: central now")
            allow()
        } else if peripheral != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.activated else { return }
                self.log.notice("accessories: no answer in 5 s; central without migration")
                self.allow()
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.session == nil { self.activate() }
                if self.waitsForScreen { self.migrate() }
                self.checkGone()
            }
        }
        activate()
    }

    /// Runs [block] with Apple's list loaded.
    func ready(_ block: @escaping () -> Void) {
        if activated { block(); return }
        waiting.append(block)
        if session == nil { activate() }
    }

    var isEmpty: Bool {
        guard #available(iOS 18.0, *) else { return true }
        return accessories.isEmpty
    }

    func has(name: String) -> Bool {
        guard #available(iOS 18.0, *) else { return false }
        return accessories.contains { $0.displayName == name }
    }

    @available(iOS 18.0, *)
    private var accessories: [ASAccessory] {
        (askSession?.accessories ?? []).filter { a in a.bluetoothIdentifier.map { !removed.contains($0) } ?? true }
    }

    /// Apple's card, for phones advertising iBridge's service. No central may be alive.
    func showCard(name: String, done: @escaping (Answer) -> Void) {
        guard #available(iOS 18.0, *), let s = askSession, activated, card == nil else { done(.closed); return }
        let d = ASDiscoveryDescriptor()
        d.bluetoothServiceUUID = Proto.service
        if !plain { d.supportedOptions = [.bluetoothPairingLE] }
        card = done
        cards += 1
        cardAdded = false
        cardID = nil
        log.notice("accessories: card, Bluetooth pairing \(self.plain ? "later" : "in it", privacy: .public)")
        s.showPicker(for: [ASPickerDisplayItem(name: name, productImage: Self.picture, descriptor: d)]) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.log.notice("accessories: card answered, error \(String(describing: error), privacy: .public)")
                if let error { self.endCard((error as? ASError)?.code == .discoveryTimeout ? .notFound : .closed) }
            }
        }
    }

    /// Takes every phone off Apple's list, or only [id]. From iOS 26 Apple asks the user first.
    func remove(_ id: UUID? = nil, done: @escaping (Removal) -> Void) {
        guard #available(iOS 18.0, *), activated else { done(.failed); return }
        remove(accessories.filter { id == nil || $0.bluetoothIdentifier == id }, .removed, done)
    }

    @available(iOS 18.0, *)
    private func remove(_ list: [ASAccessory], _ result: Removal, _ done: @escaping (Removal) -> Void) {
        guard let a = list.first, let s = askSession else {
            known = !isEmpty
            done(result)
            return
        }
        if let id = a.bluetoothIdentifier { removed.insert(id) }
        s.removeAccessory(a) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.log.notice("accessories: removed \(a.bluetoothIdentifier?.uuidString.prefix(8) ?? "-", privacy: .public), error \(String(describing: error), privacy: .public)")
                var next = result
                if let error {
                    if let id = a.bluetoothIdentifier { self.removed.remove(id) }
                    next = (error as? ASError)?.code == .userCancelled ? .kept : .failed
                }
                self.remove(Array(list.dropFirst()), result == .removed ? next : result, done)
            }
        }
    }

    private func allow() {
        let start = central
        central = nil
        start?()
    }

    @available(iOS 18.0, *)
    private var askSession: ASAccessorySession? { session as? ASAccessorySession }

    private func activate() {
        guard #available(iOS 18.0, *), session == nil else { return }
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
            if !isEmpty {
                known = true
                allow()
            } else if peripheral != nil, central != nil, !known {
                migrate()
            } else {
                checkGone()
            }
            let blocks = waiting
            waiting = []
            blocks.forEach { $0() }
        case .accessoryAdded:
            if let id = event.accessory?.bluetoothIdentifier { removed.remove(id) }
            known = true
            if card != nil {
                cardAdded = true
                cardID = event.accessory?.bluetoothIdentifier
            }
        case .accessoryRemoved:
            if let id = event.accessory?.bluetoothIdentifier, !removed.insert(id).inserted { return }
            known = !isEmpty
            if !known { onRemoved?() }
        case .migrationComplete:
            finish("migration complete")
        case .pickerSetupFailed:
            plain.toggle()
        case .pickerDidDismiss:
            if migrating { finish("sheet closed") }
            // The added phone or the error may still be on its way.
            let n = cards
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let self, self.cards == n { self.endCard(.closed) }
            }
        case .invalidated:
            session = nil
            activated = false
            endCard(.closed)
            if known || peripheral != nil { allow() }
        default:
            break
        }
    }

    private func endCard(_ answer: Answer) {
        guard let done = card else { return }
        card = nil
        done(cardAdded ? .added(cardID) : answer)
    }

    /// A phone was set up, yet the list is empty: it was removed in Settings while iBridge was closed, or iBridge was
    /// reinstalled (the Keychain keeps the peer, Apple's list goes with the app). Checked twice, and only on screen: a wrong
    /// answer here would unlink the phone.
    private func checkGone() {
        guard gone else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.gone else { return }
            self.log.notice("accessories: none left")
            self.known = false
            self.onRemoved?()
        }
    }

    private var gone: Bool {
        (known || hasPeer && !migrating && peripheral == nil) && activated && isEmpty && card == nil && UIApplication.shared.applicationState == .active
    }

    private func migrate() {
        guard #available(iOS 18.0, *), let id = peripheral, let s = askSession, !migrating else { return }
        // The sheet cannot show in the background (ASError 550): wait for the app to come to the screen.
        waitsForScreen = UIApplication.shared.applicationState != .active
        if waitsForScreen {
            log.notice("accessories: migration waits for the app on screen")
            return
        }
        let d = ASDiscoveryDescriptor()
        d.bluetoothServiceUUID = Proto.service
        let item = ASMigrationDisplayItem(name: name, productImage: Self.picture, descriptor: d)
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

    private func finish(_ why: String) {
        migrating = false
        if !isEmpty || why == "migration complete" { known = true }
        log.notice("accessories: \(why, privacy: .public); known \(self.known, privacy: .public)")
        allow()
    }

    /// Approved picture "Linked phone" (P5-Pairing), also in the iPhone's Settings › Accessories. 180 × 120 pt is the card's
    /// space; transparent around, for light and dark.
    private static let picture: UIImage = {
        let size = CGSize(width: 180, height: 120)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: size, format: format).image { r in
            func fill(_ rect: CGRect, _ radius: CGFloat, _ hex: UInt32) {
                UIColor(hex: hex).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
            }
            func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: UInt32) {
                fill(CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2), radius, hex)
            }
            fill(CGRect(x: 59, y: 1, width: 62, height: 118), 14, 0x8A93A3)
            fill(CGRect(x: 60.5, y: 2.5, width: 59, height: 115), 12.5, 0x0E1A2B)
            fill(CGRect(x: 64, y: 6, width: 52, height: 108), 9.5, 0x1D5BD8)
            dot(90, 13, 2.4, 0x0E1A2B)
            fill(CGRect(x: 80, y: 57.5, width: 20, height: 5), 0, 0xFFFFFF)
            dot(77, 60, 9, 0xFFFFFF)
            dot(103, 60, 9, 0xFFFFFF)
        }
    }()
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
