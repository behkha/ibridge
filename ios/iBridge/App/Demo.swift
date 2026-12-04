import UIKit

/// Launch arguments `-demo <scenario>` fill the store with the mockups' content, for CI screenshots.
/// Scenarios: messages, calls, calls-offline, conversation, keypad, keypad-text, contacts, settings, pairing, pairing-code,
/// pairing-card, pairing-linking, pairing-closed, pairing-notfound, pairing-other (P5-Pairing).
/// messages-card (the pill's card), messages-link (the pill relinking), pairing-done, pairing-done-code (M8-MotionTheme).
/// `-appearance dark` sets the theme; `-motionAt 0.4` holds every clip at that second.
/// Stage 1 of the nineteen features (F4): contacts-search (clear button), jump (scrolled up, 2 new), lock (the cover),
/// dictating (the composer listening). The swipe to call is driven by `ios/Shots`, not a scenario.
/// Stage 2: phone (the Phone tab linked), phone-offline (out of reach), settings (the Settings page behind the gear),
/// activity (All activity), contacts-birthday (a contact page with a birthday and notes).
/// Stage 3: spam (Messages with a possible-spam row), spam-chat (its conversation with the banner), icon (the app icon
/// picker, pushed from Settings); settings and icon show the handset on green as the chosen icon, as the mockup does.
/// Android relays calls in all of them (call key, blue call-back icons) except keypad-text and settings (the Settings row).
/// Stage 4: widget-small, widget-medium (the widget's own views at its sizes on a wallpaper: WidgetKit can't be launched).
/// No Bluetooth, no persistence.
enum Demo {
    struct Scenario { var name: String; var tab: Int }

    /// The widget scenario, if this launch is one.
    static var widgetScenario: String? { scenario().map(\.name).flatMap { $0.hasPrefix("widget") ? $0 : nil } }

    static func scenario() -> Scenario? {
        guard let name = UserDefaults.standard.string(forKey: "demo") else { return nil }
        let tabs = ["calls": 1, "keypad": 2, "contacts": 3, "settings": 4, "phone": 4, "activity": 4, "icon": 4]
        return Scenario(name: name, tab: tabs.first { name.hasPrefix($0.key) }?.value ?? 0)
    }

    /// A drawn stand-in for a contact photo: a figure on a gradient.
    private static func portrait(_ hue: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 720, height: 720)).image { r in
            let c = r.cgContext
            let colors = [UIColor(hue: hue, saturation: 0.45, brightness: 0.95, alpha: 1).cgColor, UIColor(hue: hue, saturation: 0.7, brightness: 0.45, alpha: 1).cgColor]
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 720, y: 720), options: [])
            }
            UIColor(hue: hue, saturation: 0.25, brightness: 0.25, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: 110, y: 500, width: 500, height: 440))
            c.fillEllipse(in: CGRect(x: 225, y: 150, width: 270, height: 300))
            UIColor(hue: 0.07, saturation: 0.35, brightness: 0.88, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: 255, y: 210, width: 210, height: 270))
        }
    }

    @MainActor
    static func apply(_ s: Scenario, to store: Store) {
        store.isDemo = true
        let fa = Locale.current.language.languageCode?.identifier == "fa"
        store.peer = PairedPeer(publicKey: Data(), name: "Pixel 8a")
        let cal = Calendar.current
        func today(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: Date())! }
        func daysAgo(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(byAdding: .day, value: -d, to: today(h, m))! }
        // The mockup's last call is on "Saturday": the latest Saturday 2 to 6 days back, when there is one.
        let saturday = (2...6).first { cal.component(.weekday, from: daysAgo($0, 10, 0)) == 7 } ?? 4

        let texts: [(String, String, Date, String, Int)] = fa ? [
            ("سارا احمدی", "+989121110001", today(14, 8), "دم ساختمونم، درِ آبی کنار داروخانه", 2),
            ("", "30004505", today(14, 7), "کد ورود شما ۴۸۲۹۱۳ است. آن را به کسی ندهید.", 0),
            ("مامان", "+989121110002", today(13, 41), "ناهار خوردی؟ وقت کردی زنگ بزن", 1),
            ("رضا کریمی", "+989121110003", today(11, 20), "فاکتور رو فرستادم، واریز فردا صبح می‌رسه", 0),
            ("پیک", "+989121110004", daysAgo(1, 16, 2), "بستهٔ شما بین ساعت ۱۶ تا ۱۹ تحویل داده می‌شود", 0),
            ("ندا جعفری", "+989121110005", daysAgo(1, 9, 30), "آره حتماً، پنجشنبه می‌بینمت", 0),
        ] : [
            ("Sara Ahmadi", "+989121110001", today(14, 8), "I’m outside the building, the blue door next to the pharmacy", 2),
            ("", "30004505", today(14, 7), "Your login code is 482913. Do not share it with anyone.", 0),
            ("Mom", "+989121110002", today(13, 41), "Did you eat? Call me when you’re free", 1),
            ("Reza Karimi", "+989121110003", today(11, 20), "Sent the invoice, the transfer should land tomorrow morning", 0),
            ("Courier", "+989121110004", daysAgo(1, 16, 2), "Your parcel is out for delivery between 16:00 and 19:00", 0),
            ("Neda Jafari", "+989121110005", daysAgo(1, 9, 30), "Haha yes, see you Thursday", 0),
        ]
        var n = 0
        for (name, addr, ts, body, unread) in texts {
            if !name.isEmpty { _ = store.tint(for: addr) }
            for i in 0..<max(unread, 1) {
                n += 1
                // Sara's second unread text is a different one (the conversation screen shows both).
                let text = i == 1 && addr == "+989121110001" ? (fa ? "زنگ خراب است" : "Buzzer doesn’t work") : body
                store.messages["\(n)"] = SMS(id: "\(n)", thread: addr, addr: addr, name: name.isEmpty ? nil : name, body: text,
                                             ts: ts.addingTimeInterval(Double(-i)), dir: "in", read: unread == 0, sim: 2, state: "ok")
            }
        }
        store.latestCode = OneTimeCode(sms: "2", code: "482913", from: "30004505", ts: Date())
        store.messages["2"]?.code = "482913"

        let calls: [(String, String, Date, Int)] = [
            ("Mom", "missed", today(13, 55), 2), ("Sara Ahmadi", "in", today(12, 30), 2),
            ("+98 21 8820 4410", "missed", today(11, 2), 1), ("Reza Karimi", "out", today(10, 47), 2),
            ("Courier", "in", daysAgo(1, 18, 0), 1), ("Neda Jafari", "out", daysAgo(1, 15, 0), 2),
            ("Dr. Moradi Clinic", "in", daysAgo(saturday, 10, 0), 1),
        ]
        var c = 0
        for (name, kind, ts, sim) in calls {
            let repeats = name == "Mom" ? 2 : 1
            for i in 0..<repeats {
                c += 1
                let isNumber = name.hasPrefix("+")
                store.calls["\(c)"] = Call(id: "\(c)", addr: isNumber ? name : name, name: isNumber ? nil : name, kind: kind,
                                           ts: ts.addingTimeInterval(Double(-i * 60)), dur: kind == "in" ? 240 : kind == "out" ? 720 : 0, sim: sim)
            }
        }
        // Earlier turns of the Sara thread, for the conversation screen.
        let sara: [(String, Date, String)] = fa ? [
            ("in", today(13, 52), "سلام، کلیدها رو برات میارم. خونه‌ای؟"),
            ("out", today(13, 58), "آره، بیا بالا، طبقه چهارم"),
            ("out", today(14, 1), "رسیدی پیام بده"),
        ] : [
            ("in", today(13, 52), "Hi, I’m bringing the keys over. Are you home?"),
            ("out", today(13, 58), "Yes, come up, 4th floor"),
            ("out", today(14, 1), "Text me when you’re here"),
        ]
        // jump: an earlier day of the Sara thread, long enough to scroll (mockup F4, frame 5).
        let earlier: [(String, String, String)] = s.name != "jump" ? [] : fa ? [
            ("out", "10:14", "لوله‌کش اومد؟"), ("in", "10:31", "آره، شیر آب رو درست کرد و پکیج رو هم دید"),
            ("in", "10:31", "می‌گه شیر اصلی ماه بعد باید عوض بشه"), ("out", "10:40", "باشه، یکی سفارش می‌دم"),
            ("in", "10:41", "مرسی!"), ("in", "12:05", "راستی کلید زاپاس پیش توئه؟"), ("out", "12:20", "آره، تو کشوی میز"),
            ("in", "12:22", "عالی، فردا میام برش می‌دارم"), ("out", "12:30", "باشه، تا ساعت شش خونه‌م"),
            ("in", "18:10", "رسیدم خونه، فردا می‌بینمت"),
        ] : [
            ("out", "10:14", "Did the plumber come?"), ("in", "10:31", "Yes, he fixed the tap and checked the boiler"),
            ("in", "10:31", "He says the valve needs replacing next month"), ("out", "10:40", "OK, I’ll order one"),
            ("in", "10:41", "Thanks!"), ("in", "12:05", "Do you still have the spare key?"), ("out", "12:20", "Yes, in the desk drawer"),
            ("in", "12:22", "Great, I’ll pick it up tomorrow"), ("out", "12:30", "OK, I’m home until six"),
            ("in", "18:10", "Home now, see you tomorrow"),
        ]
        for (i, (dir, hm, body)) in earlier.enumerated() {
            n += 1
            let parts = hm.split(separator: ":").compactMap { Int($0) }
            store.messages["\(n)"] = SMS(id: "\(n)", thread: "+989121110001", addr: "+989121110001", name: fa ? "سارا احمدی" : "Sara Ahmadi",
                                         body: body, ts: daysAgo(1, parts[0], parts[1]).addingTimeInterval(Double(i)), dir: dir, read: true, sim: 2, state: "ok")
        }
        for (dir, ts, body) in sara {
            n += 1
            store.messages["\(n)"] = SMS(id: "\(n)", thread: "+989121110001", addr: "+989121110001", name: fa ? "سارا احمدی" : "Sara Ahmadi",
                                         body: body, ts: ts, dir: dir, read: true, sim: 2, state: ts == today(14, 1) ? "failed" : "ok")
        }

        let people: [(String, String)] = fa ? [
            ("سارا احمدی", "+98 912 111 0001"), ("رضا کریمی", "+98 912 111 0003"), ("مامان", "+98 912 111 0002"),
            ("ندا جعفری", "+98 912 111 0005"), ("مطب دکتر مرادی", "+98 21 8820 4410"),
        ] : [
            ("Sara Ahmadi", "+98 912 111 0001"), ("Reza Karimi", "+98 912 111 0003"), ("Mom", "+98 912 111 0002"),
            ("Neda Jafari", "+98 912 111 0005"), ("Dr. Moradi Clinic", "+98 21 8820 4410"), ("Ali Rostami", "+98 935 220 1187"),
            ("Behnaz Tehrani", "+98 912 404 7719"), ("Courier", "+98 912 111 0004"), ("Farid Nouri", "+98 919 553 0042"),
            ("Golnar Sadeghi", "+98 912 870 3321"), ("Hamid Bahrami", "+98 935 118 9020"),
        ]
        // contacts-search: a second name starting like the typed search (mockup F4, frame 4).
        let searchMatch: [(String, String)] = s.name == "contacts-search" ? [(fa ? "ریحانه امینی" : "Reyhaneh Amini", "+98 912 660 1902")] : []
        store.contacts = (people + searchMatch).enumerated().map { i, c in Contact(id: "c\(i)", name: c.0, phones: [.init(n: c.1, label: "mobile")]) }
        store.status = PhoneStatus(battery: 82, charging: false,
                                   sims: [.init(sim: 1, carrier: "Irancell", signal: 3), .init(sim: 2, carrier: "MCI", signal: 4)],
                                   perms: [:], name: "Pixel 8a")

        store.link = s.name.hasSuffix("offline") ? .outOfReach(since: today(14, 2)) : .linked
        // Feature round 3: pins, pins-chat, sync, sync-paused, sync-offline, settings-sync.
        if s.name.hasPrefix("pins") {
            store.pinnedChats = ["+989121110002", "+989121110003"].map { PinnedChat(addr: $0, ts: Date()) }
            store.pinnedTexts = ["1": Date(), "\(n - 1)": Date().addingTimeInterval(-60)]
        }
        if s.name.contains("sync") {
            store.demoRuns(["sms": SyncRun(done: 7740, left: 4740), "calls": SyncRun(done: 1950, left: 0), "contacts": SyncRun(done: 118, left: 294)])
            store.inCall = s.name == "sync-paused"
        }
        if s.name == "pins-chat" { store.demoThread = "+989121110001" }
        // contacts (posters), contacts-page, contacts-plain: photos are drawn here, no real faces.
        store.photos.demo = Dictionary(uniqueKeysWithValues: [(0, 0.06), (1, 0.5), (2, 0.02), (3, 0.58), (5, 0.72), (6, 0.9)].map { i, hue in ("c\(i)", portrait(hue)) }
            .filter { id, _ in store.contacts.contains { $0.id == id } })
        if !s.name.hasPrefix("contacts-none") { for i in [0, 1, 2, 4] where i < store.contacts.count { store.contacts[i].star = true } }
        if s.name == "contacts-page" || s.name == "contacts-call" { store.demoContact = "c0" }
        if s.name == "contacts-plain" { store.demoContact = "c4" }
        // call-screen, call-keypad, call-failed, call-nophoto, call-strip, contacts-call (P4-CallScreen).
        if s.name.hasPrefix("call-") || s.name == "contacts-call" {
            let addr = s.name == "call-nophoto" || s.name == "call-failed" ? "+982188204410" : "+989121110001"
            let active = s.name != "call-screen" && s.name != "call-nophoto"
            store.activeCall = ActiveCall(id: UUID(), addr: addr, outgoing: true, phase: s.name == "call-failed" ? .failed : active ? .active : .calling,
                                          since: active ? Date().addingTimeInterval(-72) : nil, muted: s.name == "call-muted")
            store.callShown = s.name != "call-strip" && s.name != "contacts-call"
        }
        if s.name == "conversation" { store.demoThread = "+989121110001" }
        if s.name == "contacts-search" { store.demoQuery = fa ? "ر" : "Re" }
        // Stage 2: the Phone tab, its pages, and a contact's birthday and notes (mockup F4, sections 1, 2, "Same in every option").
        if ["phone", "phone-offline", "settings", "activity", "widget-small", "widget-medium"].contains(s.name) {
            store.status = PhoneStatus(battery: 78, charging: true, sims: [.init(sim: 1, carrier: "Irancell", signal: 3)], perms: [:], name: "Pixel 8a",
                                       storage: .init(free: 96_000_000_000, total: 256_000_000_000), net: "wifi", dnd: false)
            store.statusAt = today(14, 12)
            store.rssi = -55
            store.leftBehindAlert = true
            store.awayLog = [AwayPeriod(from: today(9, 12), to: today(9, 15))]
        }
        if s.name == "phone-offline" {
            store.status?.battery = 61
            store.status?.charging = false
            store.link = .outOfReach(since: today(14, 12))
        }
        if s.name == "settings" || s.name == "activity" { store.demoPage = s.name }
        if s.name == "contacts-birthday" {
            store.demoContact = "c0"
            let soon = cal.date(byAdding: .day, value: 12, to: Date())!
            let g = Calendar(identifier: .gregorian) // the wire's dates are Gregorian; Persian's own calendar is not
            let md = String(format: "--%02d-%02d", g.component(.month, from: soon), g.component(.day, from: soon))
            store.contacts[0].dates = [.init(d: md, kind: "birthday")]
            store.contacts[0].note = fa ? "واحد ۱۲، طبقه چهارم. زنگ خراب است، از پایین زنگ بزن."
                : "Flat 12, 4th floor. The buzzer doesn’t work, call from downstairs."
        }
        if s.name == "jump" { store.demoThread = "+989121110001"; store.demoJump = 2 }
        // Stage 3 (mockup F4 sections 3 and 4): an unknown mobile number with a shortened link and a fee to pay.
        if s.name.hasPrefix("spam") {
            n += 1
            let body = fa ? "مرسوله شما در گمرک مانده است. هزینه را امروز پرداخت کنید: bit.ly/3xPost"
                : "Your parcel is held at customs. Pay the fee today: bit.ly/3xPost"
            store.messages["\(n)"] = SMS(id: "\(n)", thread: "+989000412233", addr: "+989000412233", name: nil, body: body,
                                         ts: today(13, 2), dir: "in", read: true, sim: 2, state: "ok")
            if s.name == "spam-chat" { store.demoThread = "+989000412233" }
        }
        if s.name == "settings" || s.name == "icon" { store.appIcon = AppIcon(glyph: .handset, colour: .green) }
        if s.name == "icon" { store.demoPage = "icon" }
        if s.name == "dictating" {
            store.demoThread = "+989121110001"
            store.demoDictation = fa ? "دارم میام، ده دقیقه دیگه" : "I’m on my way, ten more minutes"
        }
        store.audioState = s.name == "settings" || s.name == "keypad-text" ? "setup" : "ready"
        if s.name.hasPrefix("keypad") { store.demoNumber = "09121110001" }
        if s.name.hasPrefix("pairing") { store.peer = nil; store.link = .unpaired }
        store.cardOpen = s.name == "pairing-card"
        let galaxy = Fmt.isolate("Galaxy S21 Ultra")
        switch s.name {
        case "pairing-closed":
            store.pairingError = String(localized: "\(galaxy) isn’t connected.")
            store.pairingFix = .connect
        case "pairing-notfound":
            store.pairingError = String(localized: "Can’t find \(galaxy). Keep its pairing code open and nearby.")
            store.pairingFix = .tryAgain
        case "pairing-other":
            store.peer = PairedPeer(publicKey: Data(), name: "Galaxy S21 Ultra")
            store.pairingError = String(localized: "This is \(Fmt.isolate("Pixel 8a")). Unlink \(galaxy) first.")
            store.pairingFix = .unlink
        default: break
        }
    }
}
