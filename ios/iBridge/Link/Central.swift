import CoreBluetooth
import Foundation
import os
import UIKit

/// The iPhone as BLE central (PROTOCOL.md section 1): finds the Android peripheral, runs the handshake,
/// keeps reconnecting in the background through state restoration.
@MainActor
final class Central: NSObject {
    private let store: Store
    private var manager: CBCentralManager!
    private let log = Logger(subsystem: "app.ibridge", category: "link")

    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var handshake: Handshake?
    private var framer = Framer()
    private var deframer = Deframer()
    /// Packets waiting to go, oldest first: handshake messages and sealed `DATA`.
    private var packets: [Data] = []
    /// `AUDIO` plaintexts, sealed when they go out; they pass `packets` at a packet boundary (PROTOCOL.md 2, "Priority").
    private var audio: [Data] = []
    /// Chunks of the packet on the air. Packets are split only when they start, so chunk SEQs stay in send order.
    private var chunks: [Data] = []
    /// Relayed calls: CallKit, the call messages and the call's sound.
    let calls: CallManager
    /// The `bench` run in progress, if any.
    private var bench: Bench?
    private var benchOnLive = UserDefaults.standard.bool(forKey: "bench")

    /// Set while the user is pairing; cleared on success or failure.
    private var pairing: PairingStart?
    private var pairingStarted = Date.distantPast
    /// A pairing asked for while the unlinked phone is being told or taken off Apple's list.
    private var queued: PairingStart?
    /// Counts the pairing's waits for the phone, so only the newest one ends it.
    private var waits = 0
    /// This pairing's phone was just added on Apple's card.
    private var fromCard = false
    private var cardID: UUID?
    /// Pairings in a row the listed phone refused: its code is closed, or it is the wrong phone.
    private var refusals = 0
    /// Counts pair() calls: a pairing started again leaves the older one's late answers unused.
    private var tries = 0
    /// When each QR was first scanned: its token lasts 5 minutes on Android.
    private var scanned: [Data: Date] = [:]
    /// When the last central was released; the card waits until it is surely gone.
    private var centralGone = Date.distantPast
    /// The phone's name at the last pairing: a typed code lists it on Apple's card as "Android phone".
    private var lastName: String? {
        get { UserDefaults.standard.string(forKey: "peer-name") }
        set { UserDefaults.standard.set(newValue, forKey: "peer-name") }
    }
    /// Unlinked a moment ago over a live link; its NOT_PAIRED is on the way.
    private var leaving = false
    private var removing = false
    /// The unlinked phone leaves Apple's list once it was told.
    private var forget: Bool {
        get { UserDefaults.standard.bool(forKey: "ask-forget") }
        set { UserDefaults.standard.set(newValue, forKey: "ask-forget") }
    }
    /// Peripherals that answered NOT_PAIRED: someone else's iBridge. Ignored for 15 minutes.
    private var ignored: [UUID: Date] = [:]
    /// The Android phone the user unlinked while it was out of reach: kept only to tell it `unpair` at the next link.
    private var retired: PairedPeer? {
        didSet { if let retired, let d = try? JSONEncoder().encode(retired) { Keychain.write("ibridge-retired", d) } else { Keychain.delete("ibridge-retired") } }
    }
    /// The retired phone's peripheral: only its NOT_PAIRED ends the retirement, not another iBridge phone's.
    private var retiredID: UUID? {
        get { UserDefaults.standard.string(forKey: "retired-peripheral").flatMap(UUID.init) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "retired-peripheral") }
    }
    private var lastKnown: UUID? {
        get { UserDefaults.standard.string(forKey: "peripheral").flatMap(UUID.init) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "peripheral") }
    }

    private var watchdog: Timer?
    private var pingSentAt: Date?
    /// Connected, but Android's iBridge service wasn't there yet: its next advertisement means it is.
    private var serviceMissing = false
    /// Seconds before the next reconnect: 1, doubling to 60 while attempts keep failing; back to 1 once live.
    private var retryDelay: Double = 1

    init(store: Store) {
        self.store = store
        calls = CallManager(store: store)
        super.init()
        calls.send = { [weak self] m in self?.send(m) ?? false }
        calls.sendAudio = { [weak self] plain, at in self?.sendAudio(plain, at: at) }
        retired = Keychain.read("ibridge-retired").flatMap { try? JSONDecoder().decode(PairedPeer.self, from: $0) }
        Accessories.shared.onRemoved = { [weak self] in self?.removedInSettings() }
        Accessories.shared.start(peripheral: lastKnown, name: store.peer?.name) { [weak self] in self?.startCentral() }
        // Never sit idle while not linked, and never trust a "linked" state Android no longer shares.
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkLink() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkLink(probe: true)
                self?.tidy()
            }
        }
        store.onMorePages = { [weak self] kind, cursor in self?.sync(kind, from: cursor) }
        store.onOutbox = { [weak self] in self?.flush() }
        store.photos.send = { [weak self] m in self?.send(m) ?? false }
        store.photos.isIdle = { [weak self] in self?.photosIdle ?? false }
        store.photos.waitsForCall = { [weak self] in self?.store.syncPaused ?? false }
        store.photos.onFree = { [weak self] in self?.pumpPhotos() }
    }

    // MARK: public

    func pair(_ start: PairingStart) {
        store.pairingError = nil
        if leaving || removing { queued = start; return }
        let list = Accessories.shared
        if list.supported, let peer = store.peer, case .qr(let key, _, let name) = start, key != peer.publicKey, name != peer.name {
            pairingFailed(String(localized: "This is \(Fmt.isolate(name)). Unlink \(Fmt.isolate(peer.name)) first."), .unlink)
            return
        }
        pairing = start
        pairingStarted = Date()
        tries += 1
        if case .qr(_, let token, _) = start, scanned[token] == nil { scanned[token] = Date() }
        fromCard = false
        cardID = nil
        ignored = [:]
        disconnect()
        Notify.cancelLeftBehind() // the user is pairing with the phone at hand, not leaving it
        guard list.supported else { connectOrScan(); return }
        expectPhone()
        let n = tries
        list.ready { [weak self] in
            if let self, n == tries, pairing == start { findPhone() }
        }
    }

    func cancelPairing() {
        pairing = nil
        queued = nil
        waits += 1
        if store.peer == nil { disconnect(); manager?.stopScan() }
    }

    func unpair() {
        // `send` only queues, and Android may be out of reach: keep its key until Android shows it forgot this
        // iPhone (NOT_PAIRED from that phone), so it never waits for this iPhone forever.
        let told = send(["t": "unpair"])
        if let p = store.peer { retired = p; retiredID = lastKnown }
        lastKnown = nil
        forget = Accessories.shared.supported
        leaving = told
        store.unpair()
        guard told else { disconnect(); connectOrScan(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.disconnect() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.connectOrScan() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.farewellDone() }
    }

    // MARK: Apple's card (docs/notes/ask-pairing.md)

    /// The phone on Apple's list is tried first; a phone that isn't on it can only be found by the card.
    private func findPhone() {
        guard let start = pairing else { return }
        let list = Accessories.shared
        if list.isEmpty {
            openCard()
        } else if store.peer == nil, refusals >= 2 || isOther(start) {
            replacePhone()
        } else {
            startCentral()
            connectOrScan()
        }
    }

    /// Surely not the phone on Apple's list. A reinstalled iBridge has a new key and the same name.
    private func isOther(_ start: PairingStart) -> Bool {
        guard case .qr(let key, _, let name) = start else { return false }
        return key != store.dataOwner && name != lastName && !Accessories.shared.has(name: name)
    }

    private func replacePhone() {
        refusals = 0
        disconnect()
        remove { [weak self] result in
            guard let self, pairing != nil else { return }
            // A phone Apple still lists is hidden from the card: say so instead of searching for 30 s.
            if result == .removed { openCard() } else { notFound() }
        }
    }

    private func openCard() {
        guard let start = pairing else { return }
        stopCentral()
        store.cardOpen = true
        // The card fails while a central is alive, and a released one takes a moment to go.
        let wait = max(0, 0.5 - Date().timeIntervalSince(centralGone))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.showCard(start) }
    }

    private func showCard(_ start: PairingStart) {
        guard pairing == start else { // cancelled meanwhile
            store.cardOpen = false
            if !Accessories.shared.isEmpty || store.peer != nil { startCentral() }
            return
        }
        Accessories.shared.showCard(name: start.name ?? String(localized: "Android phone")) { [weak self] answer in
            guard let self else { return }
            store.cardOpen = false
            switch answer {
            case .added(let id) where pairing == start:
                log.notice("pairing with the phone from the card")
                fromCard = true
                cardID = id
                startCentral()
                expectPhone(within: 30)
            case .notFound where pairing == start:
                notFound()
            case .closed where pairing == start:
                pairing = nil
                pairingFailed(start.name.map { String(localized: "\(Fmt.isolate($0)) isn’t connected.") }
                    ?? String(localized: "Your Android phone isn’t connected."), .connect)
            default:
                break
            }
            if !Accessories.shared.isEmpty || store.peer != nil { startCentral() }
        }
    }

    /// The phone is right here, so it answers in seconds. Silence: it isn't the one on Apple's list, or its code is closed.
    private func expectPhone(within seconds: Double = 15) {
        waits += 1
        let n = waits
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, n == waits, pairing != nil, !store.cardOpen, !removing else { return }
            if peripheral?.state == .connected { expectPhone(); return } // the phones' own pairing questions may be up
            if store.peer == nil, !fromCard, manager?.state == .poweredOn, !Accessories.shared.isEmpty { replacePhone() } else { notFound() }
        }
    }

    private func notFound() {
        let name = pairing?.name
        pairing = nil
        pairingFailed(name.map { String(localized: "Can’t find \(Fmt.isolate($0)). Keep its pairing code open and nearby.") }
            ?? String(localized: "Can’t find your Android phone. Keep its pairing code open and nearby."), .tryAgain)
        disconnect()
        connectOrScan() // a linked phone's normal link goes on
    }

    private func pairingFailed(_ why: String, _ fix: PairingFix? = nil) {
        log.notice("pairing stopped: \(String(describing: fix), privacy: .public)")
        store.pairingError = why
        store.pairingFix = fix
    }

    private func startCentral() {
        guard manager == nil else { return }
        manager = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "app.ibridge.central"])
    }

    private func stopCentral() {
        if manager != nil { centralGone = Date() }
        disconnect()
        manager?.stopScan()
        manager?.delegate = nil
        manager = nil
    }

    private func remove(_ id: UUID? = nil, then: @escaping (Accessories.Removal) -> Void) {
        removing = true
        Accessories.shared.remove(id) { [weak self] result in
            guard let self else { return }
            removing = false
            if result == .removed { refusals = 0 }
            if Accessories.shared.isEmpty { stopCentral() }
            then(result)
            goOn()
        }
    }

    /// After Unlink: once the old phone was told, it leaves Apple's list too. Apple may ask, so only with iBridge on screen;
    /// a no to Apple's question is the user's answer, anything else is tried again the next time iBridge is open.
    private func tidy() {
        guard forget, retired == nil, store.peer == nil, pairing == nil, !removing, UIApplication.shared.applicationState == .active else { return }
        Accessories.shared.ready { [weak self] in
            guard let self, forget, retired == nil, store.peer == nil, pairing == nil, !removing, UIApplication.shared.applicationState == .active else { return }
            remove { [weak self] result in if result != .failed { self?.forget = false } }
        }
    }

    private func farewellDone() {
        guard leaving else { return }
        leaving = false
        tidy()
        goOn()
    }

    private func goOn() {
        guard let start = queued, !leaving, !removing else { return }
        queued = nil
        pair(start)
    }

    private func removedInSettings() {
        log.notice("the phone was removed in Settings")
        let name = store.peer?.name
        stopCentral()
        retired = nil
        retiredID = nil
        forget = false
        lastKnown = nil
        guard let name else { return }
        store.unpair()
        pairingFailed(String(localized: "\(Fmt.isolate(name)) was removed in Settings. Pair again."))
    }

    /// Queues the text in the outbox; it goes now when live, or once the link is back.
    @discardableResult
    func sendText(to: String, body: String, sim: Int? = nil) -> String {
        store.enqueue(to: to, body: body, sim: sim)
    }

    /// Sends queued texts and read marks, in order, while a session is live (PROTOCOL.md 6, "While the link is down").
    func flush() {
        guard store.link == .linked, let session = store.session, handshake?.isLive == true else { return }
        for i in store.outbox.indices where store.outbox[i].session == nil && !store.outbox[i].failed {
            let o = store.outbox[i]
            var m: [String: Any] = ["t": "send", "req": o.req, "to": o.to, "body": o.body]
            if let sim = o.sim { m["sim"] = sim }
            guard send(m) else { return }
            store.outbox[i].session = session
        }
        if !store.pendingRead.isEmpty {
            let ids = store.pendingRead.sorted { (Int64($0) ?? 0) < (Int64($1) ?? 0) }
            for start in stride(from: 0, to: ids.count, by: 500) {
                guard send(["t": "read", "ids": Array(ids[start..<min(start + 500, ids.count)])]) else { return }
            }
            store.pendingRead = []
        }
        for (id, on) in store.pendingStars where starsSent[id] != on {
            guard send(["t": "star", "id": id, "on": on]) else { return }
            starsSent[id] = on
        }
        store.save()
    }

    /// Stars written to this link; one still unanswered goes again on the next.
    private var starsSent: [String: Bool] = [:]

    /// Photos use the link only when it has nothing better to do.
    private func pumpPhotos() { store.photos.pump(idle: photosIdle) }

    private var photosIdle: Bool {
        store.link == .linked && handshake?.isLive == true && store.syncing.isEmpty && !store.syncPaused
    }

    func wantPhoto(_ c: Contact) {
        store.photos.open(c)
        pumpPhotos()
    }

    func declineCall(_ id: String) { send(["t": "call.decline", "call": id]) }

    /// Starts or stops Android's find-my-phone sound; its `ringing` answer sets what the button shows.
    func ringPhone(_ on: Bool) {
        guard send(["t": "ring", "on": on]) else { return }
        store.phoneSoundAsked = true
        // An Android build without find-my-phone never answers: the button comes back after 5 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.store.phoneSoundAsked = false }
    }

    // MARK: link quality (contract stage 2, feature 12)

    private var rssiTimer: Timer?

    /// Reads the signal every 2 s while the link is live and the app is in front.
    private func startRSSI() {
        rssiTimer?.invalidate()
        store.rssi = nil
        rssiTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.handshake?.isLive == true, let p = self.peripheral, p.state == .connected else {
                    self.rssiTimer?.invalidate(); self.rssiTimer = nil
                    return
                }
                if UIApplication.shared.applicationState == .active { p.readRSSI() }
            }
        }
    }

    /// Set when contacts changed during a contacts sync: one more full sync runs when it ends.
    private var contactsAgain = false

    /// Full contacts sync from `null`. Two at once would interleave their pages, so a second ask waits for the first.
    func refreshContacts() {
        store.contactsDue = true
        if store.syncing.contains("contacts") { contactsAgain = true; return }
        guard sync("contacts", from: nil) else { return }
        store.cursors["contacts"] = nil
        store.syncing.insert("contacts")
    }

    /// Asks for one page of history, packed (PROTOCOL.md 5.1).
    @discardableResult
    private func sync(_ kind: String, from cursor: String?) -> Bool {
        send(["t": "sync", "kind": kind, "cursor": cursor ?? NSNull(), "limit": 200, "z": true])
    }

    @discardableResult
    func send(_ m: [String: Any]) -> Bool {
        guard let h = handshake, h.isLive, let packet = try? h.seal(m) else { return false }
        queue(packet)
        return true
    }

    /// Queues one `AUDIO` plaintext. A sender that falls behind keeps the newest 3 and drops the oldest (PROTOCOL.md 8).
    func sendAudio(_ plain: Data, at: UInt64) {
        guard handshake?.isLive == true, rx != nil else { return }
        audio.append(plain)
        audioAt.append(at)
        if audio.count > 3 {
            audio.removeFirst()
            audioAt.removeFirst()
            audioDropped += 1
            if audioDropped % 50 == 1 { log.notice("audio: link behind, \(self.audioDropped, privacy: .public) frames dropped so far") }
        }
        pump()
    }

    private var audioDropped = 0
    /// When each of `audio` was encoded (uptime ns); the bench's records carry none.
    private var audioAt: [UInt64] = []

    /// Debug: `bench` (PROTOCOL.md 6). Android sends 500 stream-0 records, this iPhone counts them and sends 500 back.
    func startBench(n: Int = 500, size: Int = 60) {
        guard bench == nil, calls.isIdle else { log.notice("bench: busy"); return }
        let b = Bench(n: n, size: size)
        b.onFinish = { [weak self] report in
            guard let self else { return }
            bench = nil
            if let report { store.alert = report }
        }
        b.onSendReady = { [weak self] in self?.pump() }
        guard send(["t": "bench", "n": n, "size": size]) else { log.notice("bench: link not live"); return }
        bench = b
        b.started()
    }

    // MARK: connection

    /// Drops the connection and connects again; the pause lets iOS finish the cancel before the new connect,
    /// and grows while attempts keep failing (lost bond, foreign build) so the radio never spins.
    private func reconnect() {
        disconnect()
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connectOrScan() }
    }

    /// Keeps a scan and a pending connect running while not linked. With `probe`, pings a link that looks live:
    /// a restarted Android can leave the radio link up with no session behind it.
    private func checkLink(probe: Bool = false) {
        guard manager != nil, manager.state == .poweredOn, !removing, store.peer != nil || pairing != nil || retired != nil else { return }
        if let sent = pingSentAt, Date().timeIntervalSince(sent) > 5 {
            log.notice("no pong in 5 s; dropping a dead link")
            pingSentAt = nil
            disconnect()
            connectOrScan()
            return
        }
        if handshake?.isLive == true {
            if probe, pingSentAt == nil, send(["t": "ping"]) { pingSentAt = Date() }
            return
        }
        if peripheral == nil || peripheral?.state == .disconnected { reset(); connectOrScan(); return }
        if let p = peripheral, p.state == .connected, rx == nil {
            p.discoverServices([Proto.service]) // the service may have appeared since the last look
            return
        }
        if !manager.isScanning {
            log.notice("watchdog: scan was off, restarting")
            manager.scanForPeripherals(withServices: [Proto.service], options: nil)
        }
    }

    private func connectOrScan() {
        // Not while Apple asks about removing the phone: a link to it would end the pairing that replaces it.
        guard manager != nil, manager.state == .poweredOn, peripheral == nil, !removing else { return }
        if pairing == nil, store.peer == nil, retired == nil { return }
        let wanted = pairing == nil ? lastKnown : cardID
        if let id = wanted, !isIgnored(id), let p = manager.retrievePeripherals(withIdentifiers: [id]).first {
            log.notice("pending connect to \(id.uuidString.prefix(8), privacy: .public)")
            connect(p) // pending connects never time out on iOS
        }
        log.notice("scanning")
        manager.scanForPeripherals(withServices: [Proto.service], options: nil)
        if store.peer != nil, store.link == .linked { store.link = .connecting }
    }

    private func isIgnored(_ id: UUID) -> Bool {
        guard let t = ignored[id] else { return false }
        return Date().timeIntervalSince(t) < 900
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        manager.connect(p, options: nil)
    }

    private func disconnect() {
        if let p = peripheral { manager?.cancelPeripheralConnection(p) }
        reset()
    }

    private func reset() {
        store.session = nil
        starsSent = [:]
        store.photos.linkLost()
        store.commitPages() // the next session goes on from their cursor
        store.syncing = [] // pages of a dropped session never arrive
        contactsAgain = false
        pingSentAt = nil
        serviceMissing = false
        peripheral = nil
        rx = nil
        handshake = nil
        framer = Framer()
        deframer = Deframer()
        packets = []
        audio = []
        audioAt = []
        chunks = []
        bench?.cancel()
        bench = nil
        calls.linkLost()
    }

    private func lost() {
        log.notice("link lost; app state \(Self.appState, privacy: .public)")
        reset()
        if store.peer != nil {
            if case .outOfReach = store.link {} else { store.link = .outOfReach(since: store.awaySince ?? Date()) }
        }
        connectOrScan()
    }

    // MARK: packets

    private func queue(_ packet: Data) {
        guard peripheral != nil else { return }
        packets.append(packet)
        pump()
    }

    private func pump() {
        guard let p = peripheral, let rx else { return }
        while p.canSendWriteWithoutResponse {
            if chunks.isEmpty {
                guard let next = nextPacket() else { return }
                chunks = framer.split(next, chunkSize: p.maximumWriteValueLength(for: .withoutResponse))
            }
            p.writeValue(chunks.removeFirst(), for: rx, type: .withoutResponse)
        }
    }

    /// At a packet boundary a waiting `AUDIO` record goes first, then the oldest other packet.
    private func nextPacket() -> Data? {
        if audio.isEmpty, let frame = bench?.nextFrame() { audio.append(frame) }
        while !audio.isEmpty {
            let plain = audio.removeFirst()
            if !audioAt.isEmpty { calls.sendLag.add(since: audioAt.removeFirst()) }
            if let h = handshake, let packet = (try? h.sealAudio(plain)) ?? nil { return packet }
        }
        return packets.isEmpty ? nil : packets.removeFirst()
    }

    private func ready() {
        guard handshake == nil else { return } // one handshake per link
        let h = Handshake(identity: Identity.shared, myName: deviceName())
        handshake = h
        do {
            let events: [Handshake.Event]
            if let start = pairing { events = try h.startPairing(start) }
            else if let peer = store.peer { events = h.startSession(peer: peer) }
            else if let r = retired { events = h.startSession(peer: r) }
            else { disconnect(); return }
            handle(events)
        } catch { fail(error) }
    }

    private func handle(_ events: [Handshake.Event]) {
        for e in events {
            switch e {
            case .send(let p): queue(p)
            case .paired(let peer):
                pairing = nil
                queued = nil
                refusals = 0
                forget = false
                lastName = peer.name
                // Re-pairing the same Android replaces its key there. A different phone: the old one keeps waiting until Unlink on it.
                retired = nil
                PeerStore.save(peer)
                store.adopt(peer)
                lastKnown = peripheral?.identifier
                log.notice("paired with \(peer.name, privacy: .public)")
            case .live where store.peer == nil && retired != nil:
                log.notice("live with the unlinked phone: telling it unpair")
                send(["t": "unpair"]) // retired ends when that phone answers NOT_PAIRED on the next try
                retiredID = peripheral?.identifier
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.disconnect(); self?.manager?.stopScan() }
            case .live:
                log.notice("live")
                retryDelay = 1
                refusals = 0
                lastName = store.peer?.name
                store.link = .linked
                store.session = UUID().uuidString
                lastKnown = peripheral?.identifier
                manager.stopScan()
                // A ring alert from before the link dropped may be stale; Android sends `call.ring` again if it still rings.
                if let r = store.ringing { Notify.clear(r.id); store.ringing = nil }
                store.commitPages()
                for kind in ["sms", "calls"] {
                    store.syncing.insert(kind)
                    sync(kind, from: store.cursors[kind])
                }
                // A contacts sync cut off by the last link starts over.
                if store.contacts.isEmpty || store.contactsVersion < Store.contactsVersionNow || store.contactsDue { refreshContacts() }
                store.planPhotos()
                flush()
                calls.linkLive()
                startRSSI()
                if benchOnLive { benchOnLive = false; startBench() } // launch argument `-bench YES`
            case .message where store.peer == nil && pairing == nil:
                break // the unlinked phone's catch-up while `unpair` is on its way: none of it is kept
            case .message(let m) where m.str("t") == "pong":
                pingSentAt = nil
                store.widgetSoon() // a quiet live link keeps the widget's snapshot from looking old
            case .message(let m) where m.str("t") == "bench.done":
                bench?.androidDone(m)
            case .message(let m) where m.str("t") == "photo":
                store.photos.received(m)
                pumpPhotos()
            case .message(let m) where calls.handle(m):
                pumpPhotos() // a call CallKit shows: no phase-1 alert
            case .audio(let plain):
                if plain.first == 0, let bench { bench.received(plain) } else { calls.receiveAudio(plain) }
            case .message(let m):
                if m.str("t") == "starred", let id = m.str("id") { starsSent[id] = nil } // a later star is sent again, the same one too
                let contactsNowAllowed = m.str("t") == "status"
                    && (m["perms"] as? [String: Any])?["contacts"] as? Bool == true
                    && store.status?.perms["contacts"] == false
                store.apply(m)
                if contactsNowAllowed || m.str("t") == "contacts.changed" { refreshContacts() }
                if contactsAgain, m.str("t") == "page", m.str("kind") == "contacts", !store.syncing.contains("contacts") {
                    contactsAgain = false
                    refreshContacts()
                }
                if m.str("t") == "unpair" {
                    lastKnown = nil
                    pairingFailed(String(localized: "Your Android phone unlinked this iPhone. Pair again."))
                }
                pumpPhotos()
            }
        }
    }

    private func fail(_ error: Error) {
        log.error("link failed: \(String(describing: error), privacy: .public)")
        let id = peripheral?.identifier
        if let e = error as? LinkError {
            switch e {
            case .notPaired where pairing == nil:
                if let id { ignored[id] = Date() }
                if store.peer == nil, retired != nil, retiredID == nil || id == retiredID { // it forgot this iPhone
                    retired = nil
                    retiredID = nil
                    DispatchQueue.main.async { [weak self] in
                        self?.tidy()
                        self?.farewellDone()
                    }
                }
                // Our own Android no longer knows this iPhone: it was unlinked or reinstalled there.
                if id != nil, id == lastKnown {
                    lastKnown = nil
                    store.unpair()
                    pairingFailed(String(localized: "Your Android phone unlinked this iPhone. Pair again."))
                }
            case .pairingClosed where pairing != nil && Accessories.shared.supported:
                // Only the phone on Apple's list can answer: its code is closed, or the wrong phone was picked.
                refusals = fromCard ? 2 : refusals + 1
                notFound()
                return
            case .pairingClosed where pairing != nil:
                // Some other iBridge phone nearby, or ours with its pairing sheet closed. Keep looking for a while.
                if let id { ignored[id] = Date() }
                if Date().timeIntervalSince(pairingStarted) > 30 {
                    pairing = nil
                    pairingFailed(String(localized: "Can’t find your Android phone. Keep its pairing code open and nearby."))
                }
            case .badProof where fromCard && fresh(pairing):
                // The scanned code's own phone would have known it: another one was picked on the card.
                let name = pairing?.name ?? ""
                pairing = nil
                pairingFailed(String(localized: "That isn’t \(Fmt.isolate(name)). Try again."), .tryAgain)
                refusals = 2 // should Apple's question be answered with no, the next pairing asks again
                disconnect()
                remove(id) { _ in }
                return
            case .codeMismatch, .badProof:
                if pairing != nil { pairingFailed(String(localized: "The code didn’t match. Check it and try again.")); pairing = nil }
            case .tooManyAttempts:
                pairingFailed(String(localized: "Too many tries. Reopen the pairing code on Android."))
                pairing = nil
            default: break
            }
        }
        reconnect()
    }

    /// A QR scanned within its 5 minutes: a failed proof then means another phone, not a renewed code.
    private func fresh(_ start: PairingStart?) -> Bool {
        guard case .qr(_, let token, _)? = start, let at = scanned[token] else { return false }
        return Date().timeIntervalSince(at) < 270
    }

    private static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        default: "background"
        }
    }

    private func deviceName() -> String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ModelNames.name(for: model)
    }
}

extension Central: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            log.notice("bluetooth state \(central.state.rawValue, privacy: .public), restored \(self.peripheral != nil, privacy: .public)")
            store.bluetoothOn = central.state == .poweredOn // first: a link lost to Bluetooth off is not "left behind"
            guard central.state == .poweredOn else {
                // Powering off cancels connects without callbacks: forget them so power-on starts clean.
                if store.peer != nil, store.link == .linked { store.link = .outOfReach(since: Date()) }
                rssiTimer?.invalidate(); rssiTimer = nil
                reset()
                return
            }
            if let p = peripheral, handshake == nil {
                // Relaunched by state restoration: the session keys died with the old process. Handshake again.
                if p.state == .connected { p.discoverServices([Proto.service]) } else { connect(p) }
                manager.scanForPeripherals(withServices: [Proto.service], options: nil)
                return
            }
            connectOrScan()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            log.notice("state restoration")
            if let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first {
                peripheral = p
                p.delegate = self
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            log.notice("discovered \(p.identifier.uuidString.prefix(8), privacy: .public) rssi \(RSSI.intValue, privacy: .public)")
            if isIgnored(p.identifier) { return }
            if let cur = peripheral {
                // Keep a live or in-progress link to this same phone. A pending connect to an old
                // identifier is dropped: Android rotates its address, so the scan result wins.
                if cur.identifier == p.identifier || cur.state == .connected {
                    // Connected before Android's iBridge service was up: its advertising means the service is here now.
                    if cur.identifier == p.identifier, cur.state == .connected, serviceMissing {
                        serviceMissing = false
                        cur.discoverServices([Proto.service])
                    }
                    return
                }
                manager.cancelPeripheralConnection(cur)
                reset()
            }
            connect(p)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            log.notice("connected \(p.identifier.uuidString.prefix(8), privacy: .public)")
            guard p === peripheral else { return }
            rx = nil // a new link: nothing of an older one may stand in for its own subscription and handshake
            handshake = nil
            p.discoverServices([Proto.service])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            log.notice("connect failed: \(String(describing: error), privacy: .public)")
            if p == peripheral { lost() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p == peripheral { lost() } }
    }
}

extension Central: CBPeripheralDelegate {
    /// False for a late answer from a link that was dropped: the same object may already be connecting again.
    private func isCurrent(_ p: CBPeripheral) -> Bool { p === peripheral && p.state == .connected }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(p) else { return }
            // Bonded, iOS may reconnect before Android's iBridge service is up. Keep the link and look again:
            // didModifyServices or the watchdog retries discovery.
            guard let s = p.services?.first(where: { $0.uuid == Proto.service }) else {
                log.notice("connected, but Android's iBridge service isn't there yet; waiting")
                serviceMissing = true
                return
            }
            serviceMissing = false
            p.discoverCharacteristics([Proto.rx, Proto.tx], for: s)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            // A second look at the services (the watchdog's, or iBridge coming back on screen) can end after the first one:
            // subscribing again would start a second handshake on this link, and Android refuses that one.
            guard isCurrent(p), rx == nil else { return }
            rx = service.characteristics?.first { $0.uuid == Proto.rx }
            // Missing when discovery raced Android re-adding its service: start over rather than sit idle.
            guard rx != nil, let tx = service.characteristics?.first(where: { $0.uuid == Proto.tx }) else {
                log.notice("Android's iBridge characteristics missing; reconnecting")
                reconnect()
                return
            }
            p.setNotifyValue(true, for: tx)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(p) else { return }
            if c.isNotifying { ready() } else { reconnect() }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(p), let chunk = c.value, let h = handshake else { return }
            do {
                if let packet = try deframer.feed(chunk) { handle(try h.receive(packet)) }
            } catch { fail(error) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        MainActor.assumeIsolated {
            guard isCurrent(p) else { return }
            log.notice("Android's services changed")
            if invalidatedServices.contains(where: { $0.uuid == Proto.service }) {
                // Android's iBridge restarted under us: the old session is gone.
                disconnect()
                connectOrScan()
            } else if rx == nil {
                p.discoverServices([Proto.service]) // maybe iBridge's service just appeared
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        MainActor.assumeIsolated {
            let v = RSSI.doubleValue
            guard error == nil, p == peripheral, v < 0, v > -127, store.link == .linked else { return }
            // An average over about five readings (10 s): one fade doesn't move the step.
            let smooth = store.rssi.map { $0 + (v - $0) / 3 } ?? v
            store.rssi = smooth
            log.notice("rssi \(Int(v), privacy: .public) dBm, smoothed \(Int(smooth.rounded()), privacy: .public)")
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        MainActor.assumeIsolated { pump() }
    }
}

/// Marketing names for the link pill on Android ("Linked to iPhone 15"). iOS hides the user-set name.
enum ModelNames {
    static func name(for id: String) -> String {
        let table: [String: String] = [
            "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max", "iPhone12,8": "iPhone SE",
            "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max", "iPhone13,1": "iPhone 12 mini",
            "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max", "iPhone14,4": "iPhone 13 mini",
            "iPhone14,6": "iPhone SE", "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max", "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max", "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,5": "iPhone 16e",
            "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air",
        ]
        return table[id] ?? "iPhone"
    }
}
