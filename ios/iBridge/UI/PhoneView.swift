import SwiftUI

// Approved "Phone tab" and "Day feed" (design/mockups/F4-Features.html, sections 1 and 2; contract stage 2).

private struct StartPairingKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    /// Opens the pairing screen (Settings' Pair again).
    var startPairing: () -> Void {
        get { self[StartPairingKey.self] }
        set { self[StartPairingKey.self] = newValue }
    }
}

/// The fifth tab: the Android phone's card, the left-behind switch and the newest activity. Settings sit behind the gear.
struct PhoneView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    @Environment(\.startPairing) private var startPairing
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 0) {
                    header
                    if store.peer != nil {
                        PhoneCard().padding(.horizontal, 16).padding(.top, 4)
                        if !store.callsReady { Group14 { CallsRow() } }
                        if store.link == .linked { Group14 { LeftBehindRow() } }
                        let items = store.activity(limit: 3)
                        if !items.isEmpty {
                            ActivityList(items: items, open: open) {
                                Button { path.append(.activity) } label: {
                                    HStack {
                                        Text("All activity").font(.app(16, .semibold)).foregroundStyle(Palette.accent)
                                        Spacer()
                                        Chevron()
                                    }
                                    .padding(.horizontal, 16).frame(minHeight: 46)
                                    .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
                            .padding(.horizontal, 16).padding(.top, 14)
                        }
                    } else {
                        Group14 { SettingsRow(title: "Pair with your Android phone", color: Palette.accent, action: startPairing) }
                    }
                }
                // The tab bar's safe area keeps the last row scrollable clear of the bar; at rest the feed may run under it.
                .padding(.bottom, 14)
            }
            .background(Palette.groupedBg)
            .navigationTitle("Phone")
            .toolbar(.hidden, for: .navigationBar)
            .routes($path)
            .onAppear {
                guard path.isEmpty, let page = store.demoPage else { return }
                path = page == "activity" ? [.activity] : page == "icon" ? [.settings, .appIcon] : [.settings]
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { path.append(.settings) } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 22)).foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle()) // lines up with the title
            }
            .buttonStyle(.plain)
            .frame(height: 32)
            .accessibilityLabel("Settings")
            Text("Phone").font(.app(Font.isPersian ? 32 : 34, .bold)).foregroundStyle(Palette.ink)
            CallStrip() // the way back to a call, as on every tab
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
    }

    /// A text opens its chat; a call its contact, or calls back when the number has no contact.
    private func open(_ a: Activity) {
        switch a.kind {
        case .text, .code: path.append(.chat(Chat(thread: a.thread, addr: a.addr)))
        case .callIn, .callOut, .missed:
            if let c = store.contact(for: a.addr) { path.append(.contact(c.id)) }
            else if store.canCall, Store.dialable(a.addr) { central?.calls.dial(a.addr) }
            else if Store.dialable(a.addr) { path.append(.chat(Chat(thread: nil, addr: a.addr))) }
        case .away: break
        }
    }
}

/// The Android phone, seen from the iPhone: green while linked, grey with what it last knew while out of reach.
struct PhoneCard: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    /// Syncs that just ended, and when: their line becomes a tick (M8-MotionTheme).
    @State private var ended: [String: Date] = [:]

    var body: some View {
        let linked = store.link == .linked
        let ink = linked ? Palette.phoneInk : Palette.ink
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    if Motion.shared.awaySince != nil {
                        FallingDots()
                    } else {
                        LinkGlyph(linked: linked, color: linked ? Palette.linked : Palette.secondary).scaleEffect(1.6, anchor: .leading).frame(height: 16)
                    }
                    Spacer()
                    if let q = store.linkQuality {
                        HStack(spacing: 6) {
                            Bars(level: q, color: Palette.linked, height: 13)
                            Text(quality(q)).font(.app(14, .semibold)).foregroundStyle(Palette.linked)
                        }
                    }
                }
                .modifier(CardRow(index: 0))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.app(22, .semibold))
                    if let detail { Text(detail).font(.app(15)).foregroundStyle(linked ? ink : Palette.caption) }
                }
                .modifier(CardRow(index: 1))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            // Debug: hold to measure the link (`bench`, PROTOCOL.md 6); the result shows in an alert.
            .onLongPressGesture(minimumDuration: 2) { central?.startBench() }
            .accessibilityElement(children: .combine)
            ForEach(Self.kinds, id: \.0) { kind, name, done in
                if let run = store.runs[kind] {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(name)
                            Spacer(minLength: 8)
                            RollText(text: String(localized: "\(run.done.formatted()) of \((run.done + run.left).formatted())"))
                        }
                        .font(.app(15))
                        ProgressFill(value: Double(run.done) / Double(max(run.done + run.left, 1)), color: linked ? Palette.linked : Palette.secondary, round: 3)
                            .frame(height: 6)
                            .background(linked ? Palette.linkedTrack : Palette.awayFill)
                            .clipShape(Capsule())
                    }
                    .accessibilityElement(children: .combine)
                } else if let at = ended[kind] {
                    SyncDone(name: name, done: done, at: at)
                }
            }
            .modifier(CardRow(index: 2))
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                let cells = stats(linked)
                ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { i in
                    GridRow {
                        cells[i]
                        if i + 1 < cells.count { cells[i + 1] } else { Color.clear }
                    }
                }
            }
            .modifier(CardRow(index: 3))
            if linked {
                Button { central?.ringPhone(!store.phoneSound) } label: {
                    Label(store.phoneSound ? LocalizedStringKey("Stop the sound") : LocalizedStringKey("Play a sound on it"), systemImage: "bell.fill")
                        .font(.app(17, .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 48)
                        .background(Palette.strip, in: Capsule()) // under white text the green stays dark in dark mode
                }
                .buttonStyle(FilledButtonStyle())
                .disabled(store.phoneSoundAsked)
            }
        }
        .foregroundStyle(ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(linked ? Palette.linkedBg : Palette.awayCard, in: RoundedRectangle(cornerRadius: 22))
        .onChange(of: Set(store.runs.keys)) { was, now in
            guard store.peer != nil, store.link == .linked, Motion.active, !Motion.calm else { return }
            for kind in was.subtracting(now) {
                let at = Date()
                ended[kind] = at
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    if ended[kind] == at { Motion.run(.table(Table.push, 0.4)) { ended[kind] = nil } }
                }
            }
        }
    }

    private static let kinds = [("sms", String(localized: "Texts"), String(localized: "Texts up to date")),
                                ("calls", String(localized: "Calls"), String(localized: "Calls up to date")),
                                ("contacts", String(localized: "Contacts"), String(localized: "Contacts up to date"))]

    private func quality(_ q: Int) -> LocalizedStringKey {
        switch q {
        case 4: "Strong link"
        case 3: "Good link"
        case 2: "Fair link"
        default: "Weak link"
        }
    }

    private var title: String {
        let name = Fmt.isolate(store.peerName)
        switch store.link {
        case .linked: return store.peerName
        case .connecting: return String(localized: "Connecting to \(name)")
        default: return String(localized: "\(name) is out of reach")
        }
    }

    private var battery: String? {
        guard let b = store.status?.battery, b >= 0 else { return nil }
        return Fmt.battery(b)
    }

    private var detail: String? {
        switch store.link {
        case .linked: return String(localized: "Linked and encrypted")
        case .outOfReach(let since):
            let time = Fmt.time(since)
            return battery.map { String(localized: "Since \(time). Last seen at \($0).") } ?? String(localized: "Since \(time).")
        default: return nil
        }
    }

    /// Battery, each SIM, and while linked storage and internet. A field an older Android doesn't send is left out.
    private func stats(_ linked: Bool) -> [Stat] {
        let s = store.status
        var out: [Stat] = []
        if let b = s?.battery, b >= 0 {
            let label: String = !linked ? String(localized: "battery at \(Fmt.time(store.statusAt ?? Date()))")
                : s?.charging == true ? String(localized: "battery, charging") : String(localized: "battery")
            out.append(Stat(value: battery ?? "–", label: label, meter: linked ? Double(b) / 100 : nil))
        } else {
            out.append(Stat(value: "–", label: String(localized: "battery")))
        }
        let sims = s?.sims ?? []
        for sim in sims.isEmpty ? [PhoneStatus.Sim(sim: 1, carrier: "", signal: -1)] : sims {
            out.append(Stat(value: sim.carrier.isEmpty ? "–" : sim.carrier, label: String(localized: "SIM \(Fmt.digits(String(sim.sim)))"),
                            bars: linked && sim.signal >= 0 ? sim.signal : nil))
        }
        guard linked else { return out }
        if let st = s?.storage {
            out.append(Stat(value: Fmt.bytes(st.free), label: String(localized: "free of \(Fmt.bytes(st.total))"),
                            meter: 1 - Double(st.free) / Double(st.total)))
        }
        if let net = s?.net {
            let value = switch net {
            case "wifi": String(localized: "Wi‑Fi")
            case "cell": String(localized: "Mobile data")
            default: String(localized: "None")
            }
            out.append(Stat(value: value, label: String(localized: "internet")))
        }
        return out
    }
}

/// One cell of the card's grid: a value, its label, and a meter or signal bars.
private struct Stat: View {
    var value: String
    var label: String
    var meter: Double?
    var bars: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.app(17, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 6) {
                Text(label).font(.app(13)).lineLimit(1).minimumScaleFactor(0.8)
                if let bars { Bars(level: bars, color: Palette.phoneInk, height: 10) }
            }
            if let meter {
                ProgressFill(value: min(max(meter, 0), 1), color: Palette.linked, round: 2)
                    .frame(height: 4)
                    .background(Palette.phoneInk.opacity(0.16))
                    .clipShape(Capsule())
                    .padding(.top, 3)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.stat, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// Four rising bars, `level` of them solid.
struct Bars: View {
    var level: Int
    var color: Color
    var height: CGFloat

    var body: some View {
        let unit = height / 16
        HStack(alignment: .bottom, spacing: unit * 1.6) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: unit)
                    .fill(color.opacity(i < level ? 1 : 0.25))
                    .frame(width: unit * 3.4, height: unit * CGFloat(4 + i * 4))
            }
        }
        .environment(\.layoutDirection, .leftToRight) // signal bars rise left to right in Persian too
        .accessibilityHidden(true)
    }
}

/// The day feed: day headings and rows; `footer` closes the card ("All activity").
struct ActivityList<Footer: View>: View {
    var items: [Activity]
    var open: (Activity) -> Void
    @ViewBuilder var footer: Footer

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(days, id: \.0) { day, rows in
                Text(Fmt.day(day)).font(.app(13, .semibold)).foregroundStyle(Palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows) { a in
                    if a.kind == .away { ActivityRow(item: a) } else {
                        Button { open(a) } label: { ActivityRow(item: a) }.buttonStyle(.plain)
                    }
                }
            }
            footer
        }
    }

    private var days: [(Date, [Activity])] {
        let cal = Calendar.current
        var out: [(Date, [Activity])] = []
        for a in items {
            let d = cal.startOfDay(for: a.ts)
            if out.last?.0 == d { out[out.count - 1].1.append(a) } else { out.append((d, [a])) }
        }
        return out
    }
}

extension ActivityList where Footer == EmptyView {
    init(items: [Activity], open: @escaping (Activity) -> Void) {
        self.init(items: items, open: open) { EmptyView() }
    }
}

private struct ActivityRow: View {
    var item: Activity

    var body: some View {
        HStack(spacing: 12) {
            ActivityGlyph(kind: item.kind, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.app(16, .semibold)).foregroundStyle(item.kind == .missed ? Palette.missed : Palette.ink).lineLimit(1)
                Text(item.line).font(.app(14)).foregroundStyle(Palette.preview).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Fmt.time(item.ts)).font(.app(14)).tabularDigits().foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// "All activity": every item, newest first, by day.
struct ActivityPage: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        ScrollView {
            ActivityList(items: store.activity(), open: open)
        }
        .background(Palette.page)
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
    }

    private func open(_ a: Activity) {
        switch a.kind {
        case .text, .code: openRoute(.chat(Chat(thread: a.thread, addr: a.addr)))
        case .callIn, .callOut, .missed:
            if let c = store.contact(for: a.addr) { openRoute(.contact(c.id)) }
            else if store.canCall, Store.dialable(a.addr) { central?.calls.dial(a.addr) }
            else if Store.dialable(a.addr) { openRoute(.chat(Chat(thread: nil, addr: a.addr))) }
        case .away: break
        }
    }
}

/// Behind the gear: the theme, the app icon, the lock, the two switches about the Android phone, pairing.
struct SettingsPage: View {
    @Environment(Store.self) private var store
    @Environment(AppLock.self) private var lock
    @Environment(\.central) private var central
    @Environment(\.startPairing) private var startPairing
    @State private var confirmUnlink = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Group14 { AppearancePicker() } // M8-MotionTheme: Light, Dark, System
                Group14 {
                    if UIApplication.shared.supportsAlternateIcons || store.isDemo {
                        NavigationLink(value: Route.appIcon) {
                            HStack(spacing: 10) {
                                Text("App icon").font(.app(17)).foregroundStyle(Palette.ink)
                                Spacer()
                                AppIconView(icon: store.appIcon, size: 28)
                                Chevron()
                            }
                            .padding(.horizontal, 16).frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider16()
                    }
                    if lock.available {
                        LockRow()
                        Divider16()
                    }
                    SpamRow()
                }
                if store.peer != nil {
                    Group14 {
                        LeftBehindRow()
                        Divider16()
                        DNDRow()
                    }
                    Group14 {
                        SettingsRow(title: "Pair again", color: Palette.ink, chevron: true, action: startPairing)
                        Divider16()
                        SettingsRow(title: "Unlink \(Fmt.isolate(store.peerName))", color: Palette.missed) { confirmUnlink = true }
                    }
                } else {
                    Group14 { SettingsRow(title: "Pair with your Android phone", color: Palette.accent, chevron: true, action: startPairing) }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Palette.groupedBg)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .unlinkDialog($confirmUnlink, store: store) { central?.unpair() }
    }
}

private struct SpamRow: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        SwitchRow(title: "Spam filter", isOn: $store.spamFilter)
    }
}

private struct LeftBehindRow: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        SwitchRow(title: "Alert me if it gets left behind", isOn: $store.leftBehindAlert)
    }
}

private struct DNDRow: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        SwitchRow(title: "Quiet when the \(Fmt.isolate(store.peerName)) is on Do Not Disturb", isOn: $store.followDND)
    }
}

private struct SwitchRow: View {
    var title: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { Text(title).font(.app(17)).foregroundStyle(Palette.ink) }
            .tint(Palette.call)
            .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 48)
    }
}

/// Shown only while calls fall back to the phase-1 alert (P2-Calls); the word says what to fix on Android.
private struct CallsRow: View {
    @Environment(Store.self) private var store

    var body: some View {
        let reason: LocalizedStringKey = switch store.audioState {
        case "off": "Not running"
        case "unsupported": "Not supported"
        default: "Set up there"
        }
        HStack(spacing: 12) {
            Text("Calls ring on the \(Fmt.isolate(store.peerName))").font(.app(17)).foregroundStyle(Palette.ink)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Circle().fill(Palette.away).frame(width: 8, height: 8)
                Text(reason).font(.app(15)).foregroundStyle(Palette.away)
            }
            .fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsRow: View {
    var title: LocalizedStringKey
    var color: Color
    var chevron = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.app(17)).foregroundStyle(color)
                Spacer()
                if chevron { Chevron() }
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.chevron)
    }
}

private struct Divider16: View {
    var body: some View { Rectangle().fill(Palette.separator).frame(height: 1) }
}

/// A white rounded group on the grey page, 14 pt under what is above.
private struct Group14<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16).padding(.top, 14)
    }
}

extension Fmt {
    /// "96 GB" in the locale's digits; phones count storage in powers of ten, as this does.
    static func bytes(_ n: Int64) -> String {
        n.formatted(.byteCount(style: .decimal, allowedUnits: [.mb, .gb, .tb], spellsOutZero: true, includesActualByteCount: false))
    }
}

// M8-MotionTheme, from main's Settings card: the card's rows come in one by one when it drops from the pill.
private struct CardRow: ViewModifier {
    @Environment(\.cardRows) private var here
    var index: Int

    func body(content: Content) -> some View {
        content
            .opacity(here ? 1 : 0)
            .blur(radius: here ? 0 : 4)
            .animation(!here ? nil : Motion.calm ? .easeInOut(duration: 0.2) : .linear(duration: 0.12).delay(0.1 + Double(index) * 0.042), value: here)
    }
}

/// "Sync tick": the line runs to its end and bends up into a tick.
private struct SyncDone: View {
    @Environment(\.layoutDirection) private var direction
    var name: String
    var done: String
    var at: Date

    var body: some View {
        Clip(start: at, length: 0.6) { t in
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .leading) {
                    Text(name).opacity(1 - Table.ramp(t, 0.167, 0.2))
                    Text(done).opacity(Table.ramp(t, 0.167, 0.2))
                }
                .font(.app(15))
                .offset(y: 4 * Table.at(t - 0.033, Table.title, 0.5) / 100)
                LineTick(t: t, rtl: direction == .rightToLeft)
                    .stroke(Palette.linked, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(height: 6)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private struct LineTick: Shape {
        var t: Double
        var rtl: Bool

        func path(in r: CGRect) -> Path {
            let x = rtl ? r.minX + 2 : r.maxX - 22
            let y = r.midY
            var p = Path()
            p.move(to: CGPoint(x: rtl ? r.maxX : r.minX, y: y))
            p.addLine(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + 7, y: y + 5))
            p.addLine(to: CGPoint(x: x + 20, y: y - 10))
            let line = abs((rtl ? r.maxX : r.minX) - x)
            let all = line + hypot(7, 5) + hypot(13, 15)
            return p.trimmedPath(from: line / all * Table.at(t, Table.line, 0.367) / 100, to: (line + (all - line) * Table.ramp(t, 0.334, 0.6)) / all)
        }
    }
}
