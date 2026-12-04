import Foundation
import Observation
import os
import UIKit
import UserNotifications

/// Everything the screens show. The Bluetooth central writes it; the views read it. Main actor only.
@Observable
@MainActor
final class Store {
    var link: LinkState = .unpaired { didSet { linkChanged(from: oldValue) } }
    var peer: PairedPeer?
    var status: PhoneStatus?
    /// When the last `status` came: the out-of-reach card shows the battery it last knew, with this time. Kept on disk.
    var statusAt: Date?
    /// Start of the stretch without a link going on now (out of reach, or reconnecting); kept over a relaunch.
    var awaySince: Date?
    /// Stretches without a link of a minute or more, oldest first, the last 200 (the Phone tab's activity).
    var awayLog: [AwayPeriod] = []
    /// This iPhone's Bluetooth is on. Set by the central; a link lost to it off is not "left behind".
    var bluetoothOn = true { didSet { if !bluetoothOn { Notify.cancelLeftBehind() } } }
    /// The last `ringing` from Android said its sound plays (PROTOCOL.md "Find my phone").
    var phoneSound = false
    /// A `ring` went out and its `ringing` hasn't come yet.
    var phoneSoundAsked = false
    /// The link's signal, smoothed (dBm); nil while not linked or not measured yet. Set by the central.
    var rssi: Double?
    /// Settings toggles, off by default.
    var leftBehindAlert = UserDefaults.standard.bool(forKey: "left-behind") {
        didSet {
            if !isDemo { UserDefaults.standard.set(leftBehindAlert, forKey: "left-behind") }
            if !leftBehindAlert { Notify.cancelLeftBehind() }
        }
    }
    var followDND = UserDefaults.standard.bool(forKey: "follow-dnd") {
        didSet { if !isDemo { UserDefaults.standard.set(followDND, forKey: "follow-dnd") } }
    }
    /// Possible spam is flagged (stage 3); on by default.
    var spamFilter = UserDefaults.standard.object(forKey: "spam-filter") as? Bool ?? true {
        didSet { if !isDemo { UserDefaults.standard.set(spamFilter, forKey: "spam-filter") } }
    }
    /// Senders the user said are not spam (`Notify.person` keys). Kept apart from the texts, so a sync never undoes it.
    var notSpam: Set<String> = []
    /// The icon on the home screen; read from iOS at launch, changed by the picker.
    var appIcon = AppIcon.standard
    var messages: [String: SMS] = [:] { didSet { wroteTo = nil } }
    var calls: [String: Call] = [:]
    var contacts: [Contact] = [] { didSet { byDigits = nil } }
    /// Contact by the last 9 digits of its numbers; rebuilt when contacts change.
    @ObservationIgnored private var byDigits: [String: Int]?
    let photos = Photos()
    /// Stars set here that Android has not answered yet.
    var pendingStars: [String: Bool] = [:]
    /// A contacts sync asked for and not finished; kept over a lost link.
    var contactsDue = false
    /// Which contact fields the stored list has: 1 stars and photo keys, 2 dates and notes. An older list is fetched once more.
    var contactsVersion = 0
    static let contactsVersionNow = 2
    var latestCode: OneTimeCode?
    var ringing: (id: String, addr: String, name: String?)?
    /// Why the last pairing stopped, or why there is no phone any more; shown on the pairing screen.
    var pairingError: String? { didSet { if pairingError == nil { pairingFix = nil } } }
    /// What its button does, if it has one.
    var pairingFix: PairingFix?
    /// Apple's accessory card is open over the pairing screen.
    var cardOpen = false
    /// Avatar colour per address, assigned in order of first sight and kept.
    var tints: [String: Int] = [:]
    var cursors: [String: String] = [:]
    /// Kinds with a paged sync in flight; live items must not move their cursor past unfetched pages.
    var syncing: Set<String> = []
    /// Syncs longer than one page, by kind; kept over a lost link, so the progress goes on where it was.
    var runs: [String: SyncRun] = [:]
    /// Progress of `runs`, 0 to 0.99; never goes back within a run. Nil when none is running.
    private(set) var syncProgress: Double?
    /// CallKit has a call. Set by the call manager.
    var inCall = false
    /// That call, once placed or answered here; a failed one stays a moment. Set by the call manager.
    var activeCall: ActiveCall?
    /// Its screen is open; put away, a strip leads back to it.
    var callShown = false
    /// Android answers no `sync` while a call rings or is relayed (PROTOCOL.md 8).
    var syncPaused: Bool { ringing != nil || inCall }
    /// Pages of a contacts sync still running.
    private var incomingContacts: [Contact] = []
    /// Public key of the Android phone whose texts and calls are stored here.
    var dataOwner: Data?
    /// A one-off problem to show the user, e.g. a text that failed to send.
    var alert: String?
    /// Texts and read marks waiting for a live link, oldest first.
    var outbox: [Outgoing] = [] { didSet { wroteTo = nil } }
    var pendingRead: Set<String> = []
    /// Conversations kept on top, oldest pin first. iPhone only.
    var pinnedChats: [PinnedChat] = []
    /// Pinned texts: Android's id → when it was pinned. iPhone only.
    var pinnedTexts: [String: Date] = [:]
    /// Id of the live session, nil while not linked. Set by the central.
    var session: String?
    /// The conversation on screen: its texts are read as they arrive, without a banner.
    var openThread: String?
    /// Set by the central: sends what the outbox holds when the link is live.
    var onOutbox: (() -> Void)?
    /// The lock cover is up: nothing on screen is seen, so texts are not read as they arrive. Set by `AppLock`.
    var locked = false
    /// Where a notification tap wants to go; the screens take it and clear it.
    var request: Request?

    enum Request: Equatable {
        case chat(String)
        case calls
        case phone
    }

    /// `status.audio` (PROTOCOL.md 8): `ready`, `setup`, `off` or `unsupported`; a missing one means `setup`.
    /// Kept across launches so the keypad and Settings are right before the first `status`.
    var audioState: String = UserDefaults.standard.string(forKey: "audio-state") ?? "setup" {
        didSet { if !isDemo { UserDefaults.standard.set(audioState, forKey: "audio-state") } }
    }

    var isDemo = false
    /// Writes the widget's snapshot (`WidgetFeed.swift`).
    @ObservationIgnored let widget = WidgetFeed()
    /// Demo only: the conversation to open on launch.
    var demoThread: String?
    /// Demo only: the contact page to open on launch.
    var demoContact: String?
    /// Demo only: the number on the keypad.
    var demoNumber: String?
    /// Demo only: the search typed in Contacts.
    var demoQuery: String?
    /// Demo only: the conversation opens scrolled up, with this many new texts below.
    var demoJump: Int?
    /// Demo only: the composer is dictating these words.
    var demoDictation: String?
    /// Demo only: the Phone tab opens this page ("settings" or "activity").
    var demoPage: String?

    // MARK: derived

    var peerName: String { peer?.name ?? status?.name ?? "Android" }

    /// Android relays calls: incoming calls ring with CallKit, and the keypad and Calls tab can place calls.
    var callsReady: Bool { peer != nil && audioState == "ready" }
    /// Ready, and Android is in reach right now.
    var canCall: Bool { callsReady && link == .linked }

    /// Do Not Disturb is on over there and the user asked to follow it: texts and missed calls arrive silently, calls don't ring.
    var quiet: Bool { followDND && status?.dnd == true }

    /// Link quality in four steps, 4 strong to 1 weak (contract stage 2, feature 12). Cutoffs to calibrate on the phones.
    var linkQuality: Int? {
        guard link == .linked, let rssi else { return nil }
        return rssi >= -60 ? 4 : rssi >= -72 ? 3 : rssi >= -84 ? 2 : 1
    }

    /// Leaving the link opens an away stretch (and, when it wasn't this iPhone's Bluetooth or an unlink, the left-behind
    /// alert); the link coming back closes it.
    /// The link was live when the app last ran: iOS may relaunch it (state restoration) for the very drop that ends it,
    /// and that drop arrives as connecting → out of reach. Read once at launch, then kept current.
    @ObservationIgnored private var wasLinked = UserDefaults.standard.bool(forKey: "was-linked")

    private func rememberLinked(_ on: Bool) {
        guard !isDemo, on != UserDefaults.standard.bool(forKey: "was-linked") else { return }
        UserDefaults.standard.set(on, forKey: "was-linked")
    }

    private func linkChanged(from old: LinkState) {
        guard link != old else { return }
        widgetSoon()
        let relaunchedDrop = wasLinked && old == .connecting && link != .connecting && link != .linked
        if link != .connecting { wasLinked = false }
        switch link {
        case .linked:
            rememberLinked(true)
            Notify.cancelLeftBehind()
            guard let from = awaySince else { return }
            awaySince = nil
            let now = Date()
            if now.timeIntervalSince(from) >= 60 {
                awayLog.append(AwayPeriod(from: from, to: now))
                if awayLog.count > 200 { awayLog.removeFirst(awayLog.count - 200) }
            }
            save()
        case .outOfReach, .connecting:
            let since: Date
            if case .outOfReach(let t) = link { since = t } else { since = Date() }
            // Connecting at launch is not away yet; out of reach, or reconnecting after a live link, is.
            if awaySince == nil, peer != nil, old == .linked || link != .connecting { awaySince = since; save() }
            if link != .connecting { rememberLinked(false) }
            guard old == .linked || relaunchedDrop else { return }
            rssi = nil
            phoneSound = false
            phoneSoundAsked = false
            if leftBehindAlert, bluetoothOn, peer != nil, !isDemo {
                Notify.leftBehind(name: peerName, since: since, battery: status.map(\.battery).flatMap { $0 >= 0 ? $0 : nil })
            }
        case .unpaired:
            rememberLinked(false)
            Notify.cancelLeftBehind()
            awaySince = nil
            rssi = nil
            phoneSound = false
            phoneSoundAsked = false
        }
    }

    /// Stored texts plus the ones still in the outbox, shown as pending (sent to Android) or queued (waiting for it).
    private var allTexts: [SMS] {
        Array(messages.values) + outbox.map { o in
            SMS(id: "out-\(o.req)", thread: storedThread(for: o.to) ?? "to:\(o.to)", addr: o.to, name: nil, body: o.body, ts: o.ts,
                dir: "out", read: true, sim: o.sim ?? 0, state: o.failed ? "failed" : o.session == nil ? "queued" : "pending")
        }
    }

    var threads: [ThreadRow] {
        Dictionary(grouping: allTexts, by: \.thread).compactMap { id, items -> (row: ThreadRow, rank: Int?)? in
            guard let last = items.max(by: { $0.ts < $1.ts }) else { return nil }
            let title = items.compactMap(\.name).first ?? contactName(for: last.addr) ?? last.addr
            let rank = pinRank(last.addr)
            return (ThreadRow(id: id, addr: last.addr, title: title, last: last, unread: items.filter { $0.incoming && !$0.read }.count,
                             pinned: rank != nil, spam: isSpam(last)), rank)
        }.sorted { a, b in
            switch (a.rank, b.rank) {
            case let (x?, y?) where x != y: x < y
            case (.some, nil): true
            case (nil, .some): false
            default: a.row.last.ts > b.row.last.ts
            }
        }.map(\.row)
    }

    private func pinRank(_ addr: String) -> Int? { pinnedChats.firstIndex { Self.sameNumber(addr, $0.addr) } }

    func togglePin(chat addr: String) {
        if pinRank(addr) != nil { pinnedChats.removeAll { Self.sameNumber(addr, $0.addr) } } else { pinnedChats.append(PinnedChat(addr: addr, ts: Date())) }
        save()
    }

    /// The pinned texts of a conversation, newest pin first.
    func pins(in items: [SMS]) -> [SMS] {
        items.filter { pinnedTexts[$0.id] != nil }.sorted { pinnedTexts[$0.id]! > pinnedTexts[$1.id]! }
    }

    /// At most five per conversation: the oldest pin makes room.
    func togglePin(text m: SMS, in items: [SMS]) {
        if pinnedTexts[m.id] != nil { pinnedTexts[m.id] = nil } else {
            pins(in: items).dropFirst(4).forEach { pinnedTexts[$0.id] = nil }
            pinnedTexts[m.id] = Date()
        }
        save()
    }

    func conversation(_ thread: String) -> [SMS] {
        allTexts.filter { $0.thread == thread }.sorted { $0.ts < $1.ts }
    }

    var callList: [Call] { calls.values.sorted { $0.ts > $1.ts } }

    /// The code card shows the newest code from the last 10 minutes.
    var freshCode: OneTimeCode? {
        guard let c = latestCode, Date().timeIntervalSince(c.ts) < 600 || isDemo else { return nil }
        return c
    }

    /// The thread a number already has, matched on its last 9 digits like contact names.
    func threadID(for addr: String) -> String? {
        allTexts.filter { Self.sameNumber($0.addr, addr) }.max { $0.ts < $1.ts }?.thread
    }

    private func storedThread(for addr: String) -> String? {
        messages.values.filter { Self.sameNumber($0.addr, addr) }.max { $0.ts < $1.ts }?.thread
    }

    /// Short (service) numbers match exactly; full numbers on their last 9 digits (0912… vs +98912…).
    /// Senders without digits ("MyBank") match on their name.
    static func sameNumber(_ a: String, _ b: String) -> Bool {
        let x = a.filter(\.isNumber), y = b.filter(\.isNumber)
        if y.isEmpty { return x.isEmpty && a.caseInsensitiveCompare(b) == .orderedSame }
        return y.count < 9 ? x == y : x.hasSuffix(y.suffix(9))
    }

    /// A number a call can go to ("MyBank" can't).
    static func dialable(_ addr: String) -> Bool { addr.filter(\.isNumber).count >= 3 }

    func contactName(for addr: String) -> String? {
        contact(for: addr)?.name
    }

    func contact(for addr: String) -> Contact? {
        let digits = String(addr.filter(\.isNumber).suffix(9))
        guard digits.count >= 6 else { return nil }
        let all = contacts
        if digits.count < 9 { return all.first { $0.phones.contains { $0.n.filter(\.isNumber).hasSuffix(digits) } } }
        if byDigits == nil {
            var index: [String: Int] = [:]
            for (i, c) in all.enumerated() {
                for p in c.phones {
                    let d = String(p.n.filter(\.isNumber).suffix(9))
                    if index[d] == nil { index[d] = i }
                }
            }
            byDigits = index
        }
        return byDigits?[digits].map { all[$0] }
    }

    func isFavorite(_ c: Contact) -> Bool { pendingStars[c.id] ?? c.star ?? false }

    var favorites: [Contact] {
        contacts.filter(isFavorite).sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// Shown at once; Android's star follows over the outbox (PROTOCOL.md "Favorites and photos").
    func toggleStar(_ c: Contact) {
        pendingStars[c.id] = !isFavorite(c)
        save()
        onOutbox?()
    }

    /// What to fetch photos of: favorites, then everyone, recent conversations first.
    func planPhotos() {
        let recent = threads.prefix(50).compactMap { contact(for: $0.addr) }
        photos.plan(favorites: favorites, everyone: recent + contacts)
    }

    func tint(for addr: String) -> Int {
        if let t = tints[addr] { return t }
        let t = tints.count
        tints[addr] = t
        return t
    }

    // MARK: spam (contract stage 3)

    /// Content scores by text id: a list draws its rows often, the score depends on the text alone.
    @ObservationIgnored private var spamScores: [String: Int] = [:]
    /// People the user has written to (`Notify.person` keys); rebuilt when texts or the outbox change.
    @ObservationIgnored private var wroteTo: Set<String>?

    /// The gates (filter on, not marked "Not spam", incoming, no one-time code, not a contact, a chat never written in)
    /// are read live, so a sender who becomes a contact or gets a reply is no longer flagged; the score is cached.
    func isSpam(_ s: SMS) -> Bool {
        guard spamFilter, s.incoming, s.code == nil else { return false }
        let person = Notify.person(s.addr)
        guard !notSpam.contains(person), contact(for: s.addr) == nil else { return false }
        if wroteTo == nil {
            wroteTo = Set(messages.values.filter { !$0.incoming }.map { Notify.person($0.addr) } + outbox.map { Notify.person($0.to) })
        }
        guard wroteTo?.contains(person) == false else { return false }
        if let points = spamScores[s.id] { return points >= Spam.threshold }
        let points = Spam.score(sender: s.addr, body: s.body).points
        spamScores[s.id] = points
        return points >= Spam.threshold
    }

    func markNotSpam(_ addr: String) {
        notSpam.insert(Notify.person(addr))
        save()
    }

    // MARK: incoming messages (PROTOCOL.md 6)

    /// Pages of texts that arrived and are not stored yet.
    @ObservationIgnored private var waitingPages: [[String: Any]] = []

    /// A timer will commit them; only ever one.
    @ObservationIgnored private var commitTimer = false
    @ObservationIgnored private let log = Logger(subsystem: "app.ibridge", category: "sync")

    /// Stores the waiting pages, items and cursors together.
    func commitPages() {
        guard !waitingPages.isEmpty else { return }
        let pages = waitingPages
        waitingPages = []
        let started = ContinuousClock.now
        pages.forEach(page)
        saveSoon()
        widgetSoon()
        log.notice("stored \(pages.count, privacy: .public) pages of texts in \((ContinuousClock.now - started) / .milliseconds(1), format: .fixed(precision: 0), privacy: .public) ms")
        if !pendingRead.isEmpty { onOutbox?() }
    }

    func apply(_ m: [String: Any]) {
        if m.str("t") == "page", m.bool("more") == true, let kind = m.str("kind"), ["sms", "calls", "contacts"].contains(kind) {
            onMorePages?(kind, m.str("cursor")) // before the work below: the next page travels meanwhile
            if kind == "sms" { // stored once a second: the screen draws all conversations again after each change
                waitingPages.append(m)
                if !commitTimer {
                    commitTimer = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.commitTimer = false
                            self?.commitPages()
                        }
                    }
                }
                return
            }
        }
        commitPages() // what follows may be about a text in them
        switch m.str("t") {
        case "status":
            status = PhoneStatus(m)
            statusAt = Date()
            let audio = m.str("audio") ?? "setup"
            if audioState != audio { audioState = audio }
        case "sms":
            if let s = SMS(m) { insert(s, notify: true); takeCode(m, sms: s); advance("sms", to: s.id) }
        case "sms.read":
            let ids = m["ids"] as? [String] ?? []
            for id in ids where messages[id]?.read == false { messages[id]?.read = true }
            Notify.clearTexts(ids)
        case "sms.gone":
            let ids = m["ids"] as? [String] ?? []
            ids.forEach { messages[$0] = nil; pinnedTexts[$0] = nil; spamScores[$0] = nil }
            Notify.clearTexts(ids)
        case "otp":
            if let code = m.str("code"), let ts = m.date("ts") {
                latestCode = OneTimeCode(sms: m.str("sms") ?? "", code: code, from: m.str("from") ?? "", ts: ts)
            }
        case "call":
            if let c = Call(m) { addCall(c); advance("calls", to: c.id) }
        case "calls.gone":
            let ids = m["ids"] as? [String] ?? []
            ids.forEach { calls[$0] = nil }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids.map { "missed-\($0)" })
        case "starred":
            guard let id = m.str("id"), let on = m.bool("on"), pendingStars[id] == on else { break }
            pendingStars[id] = nil
            if m.bool("ok") == true {
                if let i = contacts.firstIndex(where: { $0.id == id }) { contacts[i].star = on }
                if let i = incomingContacts.firstIndex(where: { $0.id == id }) { incomingContacts[i].star = on } // the sync read it before
            } else {
                alert = String(localized: "The favorite wasn’t saved. Allow contacts for iBridge on the Android phone and try again.")
            }
        case "call.ring":
            if let id = m.str("call"), let addr = m.str("addr") {
                ringing = (id, addr, m.str("name"))
                Notify.call(id: id, from: m.str("name") ?? contactName(for: addr) ?? addr, addr: addr, quiet: quiet)
            }
        case "call.end":
            guard let id = m.str("call") else { break }
            Notify.clear(id)
            if ringing?.id == id { ringing = nil } // a missed call is announced by its call-log row: `kind` tells missed from declined
        case "page":
            page(m)
        case "sent":
            let i = outbox.firstIndex { $0.req == m.str("req") }
            if m.bool("ok") == false {
                if let i { outbox[i].failed = true }
                alert = String(localized: "Your text wasn’t sent. Check the Android phone’s signal and try again.")
            } else if let i {
                outbox[i].sent = true // stays pending until Android's own `sms` row for it arrives
            }
        case "ringing":
            phoneSound = m.bool("on") ?? false
            phoneSoundAsked = false
        case "unpair":
            unpair()
        default:
            break
        }
        if m.str("t") == "page", m.bool("more") == true { saveSoon() } else { save() }
        if !pendingRead.isEmpty { onOutbox?() }
        widgetSoon()
    }

    private func insert(_ s: SMS, notify: Bool) {
        var s = s
        let old = messages[s.id]
        if let old, old.addr != s.addr || old.body != s.body { pinnedTexts[s.id] = nil; spamScores[s.id] = nil } // a reused id: another text
        if old?.read == true { s.read = true } // read never turns back to unread (PROTOCOL.md "Read state")
        let onScreen = openThread == s.thread && UIApplication.shared.applicationState == .active && !locked
        if onScreen && s.incoming && !s.read { s.read = true; pendingRead.insert(s.id) } // sent once apply() is done
        messages[s.id] = s
        _ = tint(for: s.addr)
        // Android dates the row when it sends; 5 minutes of slack for the two phones' clocks keeps an older identical text out.
        // Only a row new to this iPhone: a re-sent one (state change, catch-up) must not take another pending text's place.
        if !s.incoming, old == nil, let i = outbox.firstIndex(where: { $0.session != nil && s.ts > $0.ts.addingTimeInterval(-300) && Self.sameNumber($0.to, s.addr)
            && $0.body.trimmingCharacters(in: .whitespacesAndNewlines) == s.body.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            outbox.remove(at: i) // Android's record of a text sent from here replaces the pending copy
        }
        if notify && old == nil && s.incoming && !s.read {
            // Possible spam arrives silently, like a text while Do Not Disturb is followed.
            Notify.text(s, from: s.name ?? contactName(for: s.addr) ?? s.addr, callable: callsReady && Self.dialable(s.addr), quiet: quiet || isSpam(s))
        }
    }

    // MARK: outgoing

    /// Queues a text; the central sends it now when live, or as soon as the link is back.
    @discardableResult
    func enqueue(to: String, body: String, sim: Int?) -> String {
        let req = UUID().uuidString
        outbox.append(Outgoing(req: req, to: to, body: body, sim: sim, ts: Date()))
        save()
        onOutbox?()
        return req
    }

    /// Retry of a failed text: the failed copy goes, a new one is queued.
    func retry(_ m: SMS) {
        if m.id.hasPrefix("out-") { outbox.removeAll { "out-\($0.req)" == m.id } } else { messages[m.id] = nil; pinnedTexts[m.id] = nil; spamScores[m.id] = nil }
        enqueue(to: m.addr, body: m.body, sim: m.sim > 0 ? m.sim : nil)
    }

    private func addCall(_ c: Call, notify: Bool = true) {
        let isNew = calls[c.id] == nil
        calls[c.id] = c
        if notify && isNew && c.kind == "missed" && Date().timeIntervalSince(c.ts) < 600 {
            Notify.missed(c, from: c.name ?? contactName(for: c.addr) ?? c.addr, callable: callsReady && Self.dialable(c.addr), quiet: quiet)
        }
    }

    /// The user is looking at this conversation: its incoming texts are read, here and (via the outbox) on Android.
    func markRead(thread: String) {
        let ids = messages.values.filter { $0.thread == thread && $0.incoming && !$0.read }.map(\.id)
        guard !ids.isEmpty else { return }
        ids.forEach { messages[$0]?.read = true }
        pendingRead.formUnion(ids)
        Notify.clearTexts(ids)
        save()
        onOutbox?()
    }

    /// Texts written to a link that dropped before Android answered, and still unknown to Android after the next
    /// full sms sync: shown as failed for the user to retry, never re-sent on their own (a duplicate is worse).
    private func failOrphans() {
        // One Android confirmed but whose row never came was sent all the same: it goes.
        outbox.removeAll { $0.session != nil && $0.session != session && $0.sent == true }
        for i in outbox.indices where outbox[i].session != nil && outbox[i].session != session && !outbox[i].failed {
            outbox[i].failed = true
        }
    }

    private func page(_ m: [String: Any]) {
        guard let kind = m.str("kind") else { return }
        let items = m["items"] as? [[String: Any]] ?? []
        switch kind {
        case "sms":
            for item in items {
                guard let s = SMS(item) else { continue }
                // Texts that arrived while the link was down: alert for the recent unread ones only.
                insert(s, notify: !s.read && Date().timeIntervalSince(s.ts) < 600)
                takeCode(item, sms: s)
            }
        case "calls": items.compactMap(Call.init).forEach { addCall($0) } // calls missed while away: recent ones alert
        case "contacts":
            // Collected apart and swapped in at the end: a sync cut off by a dropped link leaves the old list whole.
            let fresh = items.compactMap(Contact.init)
            incomingContacts = (cursors["contacts"] == nil ? [] : incomingContacts) + fresh
            if !(m.bool("more") ?? false) {
                contacts = incomingContacts; incomingContacts = []
                contactsVersion = Self.contactsVersionNow
                contactsDue = false
                photos.prune(contacts)
                planPhotos()
            }
        default: return
        }
        track(kind, items.count, m)
        cursors[kind] = m.str("cursor")
        if !(m.bool("more") ?? false) {
            syncing.remove(kind)
            if kind == "contacts" { cursors["contacts"] = nil }
            if kind == "sms" { failOrphans() }
            if syncing.isEmpty { endRuns() }
        }
    }

    /// Counts a page towards its kind's run. Before `cursors[kind]` moves: none yet means a run from the start.
    private func track(_ kind: String, _ count: Int, _ m: [String: Any]) {
        guard let left = m.int("left").map({ min(max($0, 0), 10_000_000) }), m.bool("more") == true || runs[kind] != nil else { return }
        var run = cursors[kind] == nil ? SyncRun() : runs[kind] ?? SyncRun()
        run.done += count
        run.left = left
        runs[kind] = run
        showRuns()
    }

    private func showRuns() {
        let done = runs.values.reduce(0) { $0 + $1.done }, left = runs.values.reduce(0) { $0 + $1.left }
        syncProgress = done + left == 0 ? nil : max(syncProgress ?? 0, min(0.99, Double(done) / Double(done + left)))
    }

    func endRuns() {
        runs = [:]
        syncProgress = nil
    }

    /// Demo only.
    func demoRuns(_ r: [String: SyncRun]) { runs = r; showRuns() }

    /// Set by the central: asks Android for the next page.
    var onMorePages: ((String, String?) -> Void)?

    /// The code card takes the newest code from the last 10 minutes, live or synced.
    private func takeCode(_ d: [String: Any], sms: SMS) {
        guard sms.incoming, let code = d.str("code"), !code.isEmpty, Date().timeIntervalSince(sms.ts) < 600,
              latestCode.map({ $0.ts < sms.ts }) ?? true else { return }
        latestCode = OneTimeCode(sms: sms.id, code: code, from: sms.name ?? sms.addr, ts: sms.ts)
    }

    /// Moves a sync cursor forward past a live item, unless a paged sync of that kind is still running.
    private func advance(_ kind: String, to id: String) {
        guard !syncing.contains(kind), let n = Int64(id),
              let cursor = cursors[kind], cursor.hasPrefix("v2:"), let current = Int64(cursor.dropFirst(3)),
              n > current else { return } // no v2 cursor yet: the next full sync sets it
        cursors[kind] = "v2:\(n)"
    }

    /// A newly paired phone: drop what came from a different one.
    func adopt(_ p: PairedPeer) {
        peer = p
        waitingPages = []
        if dataOwner != p.publicKey {
            messages = [:]; calls = [:]; contacts = []; cursors = [:]; latestCode = nil; tints = [:]; outbox = []; pendingRead = []; pendingStars = [:]; contactsVersion = 0
            pinnedChats = []; pinnedTexts = [:]
            spamScores = [:] // ids from another phone mean other texts; `notSpam` stays: it is about senders, not this phone's data
            awayLog = []; awaySince = nil; status = nil; statusAt = nil
            photos.prune([])
            endRuns()
            audioState = "setup"
            dataOwner = p.publicKey
        }
        save()
        widgetSoon()
    }

    func unpair() {
        waitingPages = []
        cursors = [:]
        syncing = []
        endRuns()
        outbox = [] // never send these through a phone paired later
        pendingRead = []
        pendingStars = [:]
        peer = nil
        link = .unpaired
        status = nil
        statusAt = nil
        audioState = "setup"
        PeerStore.save(nil)
        save() // what was queued for that phone is gone for good
        widgetSoon()
    }

    // MARK: persistence

    private struct Saved: Codable {
        var messages: [SMS]; var calls: [Call]; var contacts: [Contact]; var code: OneTimeCode?; var tints: [String: Int]; var cursors: [String: String]
        var owner: Data?
        var outbox: [Outgoing]?
        var read: [String]?
        var runs: [String: SyncRun]?
        var pinnedChats: [PinnedChat]?
        var pinnedTexts: [String: Date]?
        var stars: [String: Bool]?
        var contactsVersion: Int?
        var contactsDue: Bool?
        var status: PhoneStatus?
        var statusAt: Date?
        var awaySince: Date?
        var awayLog: [AwayPeriod]?
        var notSpam: [String]?
    }

    nonisolated private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("store.json")
    }

    func load() {
        photos.load()
        peer = PeerStore.load()
        link = peer == nil ? .unpaired : .connecting
        guard let data = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        messages = Dictionary(uniqueKeysWithValues: s.messages.map { ($0.id, $0) })
        calls = Dictionary(uniqueKeysWithValues: s.calls.map { ($0.id, $0) })
        contacts = s.contacts
        latestCode = s.code
        tints = s.tints
        cursors = s.cursors
        dataOwner = s.owner
        outbox = s.outbox ?? []
        pendingRead = Set(s.read ?? [])
        pinnedChats = s.pinnedChats ?? []
        pinnedTexts = s.pinnedTexts ?? [:]
        pendingStars = s.stars ?? [:]
        contactsVersion = s.contactsVersion ?? 0
        contactsDue = s.contactsDue ?? false
        runs = s.runs ?? [:]
        status = s.status
        statusAt = s.statusAt
        awayLog = s.awayLog ?? []
        notSpam = Set(s.notSpam ?? [])
        // Away when the app was last running: it still is until the link is live, since the time the link went.
        if peer != nil, let a = s.awaySince { awaySince = a; link = .outOfReach(since: a) }
        showRuns()
        widgetSoon() // a first snapshot after an update brings the widget
    }

    private static let disk = DispatchQueue(label: "app.ibridge.store")
    @ObservationIgnored private var saveDue = false
    @ObservationIgnored private var saveTimer = false

    /// Pages of a running sync share a save every 2 s, off the main thread: encoding all texts for each page would hold up
    /// the screen and the sync. Nothing is lost before it: the cursor is saved with the items, so they come again.
    private func saveSoon() {
        guard !isDemo else { return }
        saveDue = true
        if saveTimer { return }
        saveTimer = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveTimer = false
                guard self.saveDue else { return }
                self.saveDue = false
                let s = self.saved
                Self.disk.async { Self.write(s) }
            }
        }
    }

    func save() {
        guard !isDemo else { return }
        saveDue = false
        let s = saved
        Self.disk.sync { Self.write(s) } // after a page's save still being written
    }

    private var saved: Saved {
        Saved(messages: Array(messages.values), calls: Array(calls.values), contacts: contacts, code: latestCode, tints: tints, cursors: cursors, owner: dataOwner,
                      outbox: outbox, read: Array(pendingRead), runs: runs,
                      pinnedChats: pinnedChats, pinnedTexts: pinnedTexts, stars: pendingStars, contactsVersion: contactsVersion, contactsDue: contactsDue,
                      status: status, statusAt: statusAt, awaySince: awaySince, awayLog: awayLog, notSpam: Array(notSpam))
    }

    nonisolated private static func write(_ s: Saved) {
        try? JSONEncoder().encode(s).write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

enum PeerStore {
    static func load() -> PairedPeer? {
        Keychain.read("ibridge-peer").flatMap { try? JSONDecoder().decode(PairedPeer.self, from: $0) }
    }

    static func save(_ p: PairedPeer?) {
        if let p, let d = try? JSONEncoder().encode(p) { Keychain.write("ibridge-peer", d) } else { Keychain.delete("ibridge-peer") }
    }
}

/// Local notifications for texts and calls that arrive while the app is in the background.
/// Texts and missed calls are grouped per person (`threadIdentifier`, the number's last 9 digits, as pins match them).
enum Notify {
    static let callCategory = "call"
    /// Texts and missed calls each come in two categories: with Call back while Android relays calls, without it otherwise.
    static let textCategory = "text", textNoCallCategory = "text.nocall"
    static let missedCategory = "missed", missedNoCallCategory = "missed.nocall"

    static func setUp() {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        let decline = UNNotificationAction(identifier: "decline", title: String(localized: "Decline"), options: [.destructive])
        let reply = UNTextInputNotificationAction(identifier: "reply", title: String(localized: "Text back"), options: [])
        // Call back opens the app: CallKit's outgoing call needs it in front. The others run in the background.
        let callBack = UNNotificationAction(identifier: "callback", title: String(localized: "Call back"), options: [.foreground])
        let textReply = UNTextInputNotificationAction(identifier: "text.reply", title: String(localized: "Reply"), options: [])
        let read = UNNotificationAction(identifier: "text.read", title: String(localized: "Mark as read"), options: [])
        let textBack = UNTextInputNotificationAction(identifier: "missed.text", title: String(localized: "Text back"), options: [])
        c.setNotificationCategories([
            UNNotificationCategory(identifier: callCategory, actions: [decline, reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: textCategory, actions: [textReply, callBack, read], intentIdentifiers: []),
            UNNotificationCategory(identifier: textNoCallCategory, actions: [textReply, read], intentIdentifiers: []),
            UNNotificationCategory(identifier: missedCategory, actions: [callBack, textBack], intentIdentifiers: []),
            UNNotificationCategory(identifier: missedNoCallCategory, actions: [textBack], intentIdentifiers: []),
        ])
    }

    /// One conversation's notifications stack together; 0912… and +98912… are the same person.
    static func person(_ addr: String) -> String {
        let digits = addr.filter(\.isNumber)
        return digits.count >= 9 ? String(digits.suffix(9)) : addr
    }

    /// A text that waited (caught up after being away) says when it was sent.
    static func text(_ s: SMS, from: String, callable: Bool, quiet: Bool) {
        let n = UNMutableNotificationContent()
        n.title = from
        n.body = Date().timeIntervalSince(s.ts) > 120 ? "\(Fmt.time(s.ts)) · \(s.body)" : s.body
        hush(n, quiet)
        n.threadIdentifier = person(s.addr)
        n.categoryIdentifier = callable ? textCategory : textNoCallCategory
        n.userInfo = ["addr": s.addr, "thread": s.thread, "sim": s.sim]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sms-\(s.id)", content: n, trigger: nil))
    }

    static func call(id: String, from: String, addr: String, quiet: Bool = false) {
        let n = UNMutableNotificationContent()
        n.title = from
        n.body = String(localized: "Calling your Android phone")
        n.sound = .default
        n.categoryIdentifier = callCategory
        n.userInfo = ["call": id, "addr": addr]
        n.interruptionLevel = .timeSensitive
        if quiet { hush(n, true) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "call-\(id)", content: n, trigger: nil))
    }

    static func clear(_ callId: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["call-\(callId)"])
    }

    /// The ring alert goes when the call stops; a missed call leaves this one in its place.
    static func missed(_ c: Call, from: String, callable: Bool, quiet: Bool) {
        let n = UNMutableNotificationContent()
        n.title = from
        n.body = String(localized: "Missed call")
        hush(n, quiet)
        n.threadIdentifier = person(c.addr)
        n.categoryIdentifier = callable ? missedCategory : missedNoCallCategory
        n.userInfo = ["addr": c.addr, "sim": c.sim]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "missed-\(c.id)", content: n, trigger: nil))
    }

    /// Do Not Disturb followed from Android: in Notification Center, without a sound or a banner that lights the screen.
    private static func hush(_ n: UNMutableNotificationContent, _ quiet: Bool) {
        n.sound = quiet ? nil : .default
        n.interruptionLevel = quiet ? .passive : .active
    }

    static let leftBehindID = "left-behind"

    /// Five minutes after an unexpected link loss, unless the link is back by then (`cancelLeftBehind`).
    static func leftBehind(name: String, since: Date, battery: Int?) {
        let n = UNMutableNotificationContent()
        n.title = String(localized: "\(Fmt.isolate(name)) left behind?")
        let time = Fmt.time(since)
        n.body = battery.map { String(localized: "No link since \(time). Last seen at \(Fmt.battery($0)).") }
            ?? String(localized: "No link since \(time).")
        n.sound = .default
        n.userInfo = ["phone": true]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 300, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: leftBehindID, content: n, trigger: trigger))
    }

    /// At relink, also the one already shown.
    static func cancelLeftBehind() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [leftBehindID])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [leftBehindID])
    }

    /// Texts read or deleted (here or on Android) leave Notification Center.
    static func clearTexts(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids.map { "sms-\($0)" })
    }
}
