import SwiftUI

// Approved round-2 boards (canvas page "Screens round 2"): K1 Text pad, N2 Quick text, S1 Phone card.
// Phase 2 (design/mockups/P2-Calls.html): the call key, and the Settings row while calls aren't ready.

/// Round keys. When Android relays calls: a green call key with Text to its left; otherwise the Text pad of phase 1.
struct KeypadView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var onPill: () -> Void
    @State private var number = ""
    @State private var path: [Route] = []
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "+", "0", "⌫"]
    private let letters = ["2": "ABC", "3": "DEF", "4": "GHI", "5": "JKL", "6": "MNO", "7": "PQRS", "8": "TUV", "9": "WXYZ", "0": "+"]

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                TabHeader(title: "Keypad", onPill: onPill) { EmptyView() }
                Spacer(minLength: 8)
                VStack(spacing: 4) {
                    TypedNumber(text: Fmt.phone(number.isEmpty ? " " : number))
                    let name = store.contactName(for: number)
                    Button { open() } label: {
                        Text(name ?? " ").font(.app(17, .semibold)).foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(name == nil)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 22)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 26), count: 3), spacing: 14) {
                    ForEach(keys, id: \.self) { k in key(k) }
                }
                .environment(\.layoutDirection, .leftToRight)
                if store.callsReady { callKeys } else { textKey }
                Spacer(minLength: 8)
            }
            .background(Palette.page)
            .navigationTitle("Keypad")
            .toolbar(.hidden, for: .navigationBar)
            .routes($path)
            .onAppear { if let n = store.demoNumber, number.isEmpty { number = n } }
        }
    }

    private var textKey: some View {
        Button { open() } label: {
            Label("Text", systemImage: "message")
                .font(.app(17, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 30).frame(height: 56)
                .background(Palette.fill, in: Capsule())
        }
        .buttonStyle(FilledButtonStyle())
        .disabled(number.count < 3)
        .padding(.top, 22)
    }

    /// Under the pad's middle column, like the Phone app; Text sits under the left column.
    private var callKeys: some View {
        HStack(spacing: 26) {
            Button { open() } label: {
                Image(systemName: "message").font(.system(size: 26)).foregroundStyle(Palette.accent)
                    .frame(width: 78, height: 78)
                    .contentShape(Circle())
            }
            .buttonStyle(FilledButtonStyle())
            .disabled(number.count < 3)
            .accessibilityLabel("Text")
            Button { central?.calls.dial(number) } label: {
                Image(systemName: "phone.fill").font(.system(size: 32)).foregroundStyle(.white)
                    .frame(width: 78, height: 78)
                    .background(Palette.call, in: Circle())
            }
            .buttonStyle(FilledButtonStyle())
            .disabled(number.count < 3 || !store.canCall)
            .accessibilityLabel("Call")
            Color.clear.frame(width: 78, height: 78)
        }
        .padding(.top, 22)
    }

    private func open() { if number.count >= 3 { path = [.chat(Chat(thread: nil, addr: number))] } }

    @ViewBuilder private func key(_ k: String) -> some View {
        if k == "⌫" {
            Button { if !number.isEmpty { number.removeLast() } } label: {
                Image(systemName: "delete.left").font(.system(size: 26)).foregroundStyle(Palette.ink)
                    .frame(width: 78, height: 78)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")
            .opacity(number.isEmpty ? 0 : 1)
        } else {
            Button { number.append(k) } label: {
                VStack(spacing: 0) {
                    Text(Fmt.digits(k)).font(.app(34)).frame(height: 38)
                    Text(letters[k] ?? " ").font(.system(size: 10, weight: .semibold)).tracking(2).frame(height: 12)
                }
                .foregroundStyle(Palette.ink)
                .frame(width: 78, height: 78)
                .background(Palette.field, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(k)
        }
    }
}

/// The number so far: a typed digit grows in while the others make room. A long one is drawn whole, to shrink.
private struct TypedNumber: View {
    var text: String

    private struct Char: Identifiable { var id: Int; var text: String }

    /// A digit keeps its identity when a space is put before it.
    private var chars: [Char] {
        var digits = 0, spaces = 0
        return text == " " ? [] : text.map { c in
            if c == " " { spaces += 1; return Char(id: -spaces, text: " ") }
            digits += 1
            return Char(id: digits, text: String(c))
        }
    }

    var body: some View {
        Group {
            if text.count > 14 {
                Text(text).tracking(1).minimumScaleFactor(0.5)
            } else {
                HStack(spacing: 1) {
                    Text(" ").frame(width: 0) // keeps the line's height
                    ForEach(chars) { c in
                        Text(c.text)
                            .transition(.asymmetric(insertion: Motion.calm ? .identity : .scale(scale: 0.78).combined(with: .opacity).animation(.easeOut(duration: 0.15)), removal: .identity))
                    }
                }
                .animation(Motion.calm ? nil : .easeOut(duration: 0.2), value: text)
            }
        }
        .font(.app(36, .medium)).foregroundStyle(Palette.ink)
        .lineLimit(1)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityHidden(text == " ")
    }
}

/// Quick text: favorites on top; a row opens the conversation (a picker when there are several numbers).
struct ContactsView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var onPill: () -> Void
    @State private var query = ""
    @State private var path: [Route] = []
    @State private var picking: Contact?

    private var rows: [Contact] {
        let all = store.contacts.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.phones.contains { $0.n.contains(q) } }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                TabHeader(title: "Contacts", onPill: onPill) { SearchField(text: $query) }
                List {
                    let favorites = query.isEmpty ? store.favorites : []
                    if !favorites.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(favorites) { c in
                                    Button { fly("poster.", c, contact: true) { path = [.contact(c.id)] } } label: {
                                        VStack(spacing: 6) {
                                            Poster(contact: c).flightMark("poster." + c.id + ".photo")
                                            Text(Fmt.firstName(c.name)).font(.app(13)).foregroundStyle(Palette.ink).lineLimit(1)
                                                .flightMark("poster." + c.id + ".name")
                                        }
                                        .frame(width: 80)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(c.name)
                                }
                            }
                            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparatorTint(Palette.separator)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { d in d.width }
                    }
                    ForEach(rows) { c in
                        Button { open(c) } label: { ContactRow(contact: c) }
                            .buttonStyle(.plain)
                            .accessibilityAction(named: "Contact") { path = [.contact(c.id)] }
                            .overlay(alignment: .leading) { PhotoTap(contact: c, size: 40) { r in fly("contact.", c, contact: true) { path = [r] } } }
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparatorTint(Palette.separator)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
                    }
                }
                .listStyle(.plain)
                .refreshable { central?.refreshContacts() }
            }
            .background(Palette.page)
            .navigationTitle("Contacts")
            .toolbar(.hidden, for: .navigationBar)
            .routes($path)
            .onAppear { if let id = store.demoContact, path.isEmpty { path = [.contact(id)] } }
            .confirmationDialog(picking?.name ?? "", isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), titleVisibility: .visible) {
                ForEach(picking?.phones ?? [], id: \.n) { p in
                    let title = (p.label.isEmpty ? "" : p.label + "  ") + Fmt.ltr(Fmt.phone(p.n))
                    Button(title) { path = [.chat(Chat(thread: nil, addr: p.n))] }
                }
            }
        }
    }

    private func open(_ c: Contact) {
        if c.phones.count > 1 { picking = c } else if let p = c.phones.first {
            fly("contact.", c, contact: false) { path = [.chat(Chat(thread: nil, addr: p.n))] }
        }
    }

    private func fly(_ mark: String, _ c: Contact, contact: Bool, push: () -> Void) {
        Flight.shared.go(mark + c.id, name: Fmt.digits(c.name), tint: store.tintColor(for: c.phones.first?.n ?? c.id, title: c.name),
                         image: store.photos.image(c, large: contact), contact: contact, push: push)
    }
}

private struct ContactRow: View {
    @Environment(Store.self) private var store
    var contact: Contact

    var body: some View {
        let c = contact
        HStack(spacing: 12) {
            Avatar(title: c.name, tint: store.tintColor(for: c.phones.first?.n ?? c.id, title: c.name), size: 40, image: store.photos.image(c))
                .flightMark("contact." + c.id + ".photo")
            VStack(alignment: .leading, spacing: 1) {
                Text(c.name).font(.app(17, .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    .flightMark("contact." + c.id + ".name")
                if let p = c.phones.first {
                    Text(Fmt.phone(p.n))
                        .font(.app(14)).foregroundStyle(Palette.secondary)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "message").font(.system(size: 18)).foregroundStyle(Palette.accent)
        }
        .frame(height: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the conversation")
    }
}

/// Phone card: the Android home's green card, seen from the iPhone.
struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var onPill: () -> Void
    var onPair: () -> Void
    @State private var confirmUnlink = false
    @State private var name = ""
    @State private var leaving: Date?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                TabHeader(title: "Settings", onPill: onPill) { EmptyView() }
                    .environment(\.pillOpens, store.peer == nil) // the card is right below
                if store.peer != nil || leaving != nil {
                    PhoneCard(leaving: leaving.map { (name, $0) }).padding(.horizontal, 16).padding(.top, 4)
                        // Debug: hold the card to measure the link (`bench`, PROTOCOL.md 6); the result shows in an alert.
                        .onLongPressGesture(minimumDuration: 2) { central?.startBench() }
                        .transition(.modifier(active: Squash(y: 0), identity: Squash(y: 1)))
                }
                group { AppearancePicker() }
                if store.peer != nil {
                    if !store.callsReady { group { callsRow } }
                    group {
                        row("Pair again", color: Palette.ink, chevron: true, action: onPair)
                        Rectangle().fill(Palette.separator).frame(height: 1)
                        row("Unlink \(Fmt.isolate(store.peerName))", color: Palette.missed, chevron: false) { confirmUnlink = true }
                    }
                } else {
                    group { row("Pair with your Android phone", color: Palette.accent, chevron: true, action: onPair) }
                }
            }
        }
        .background(Palette.groupedBg)
        .unlinkDialog($confirmUnlink, store: store) { central?.unpair() }
        .onChange(of: store.peerName, initial: true) { if store.peer != nil { name = store.peerName } }
        .onChange(of: store.peer == nil) { _, gone in unlinked(gone) }
    }

    /// The card's ring falls, then the card closes.
    private func unlinked(_ gone: Bool) {
        guard gone, Motion.active, !Motion.calm, Motion.frozen == nil else { leaving = nil; return }
        let start = Date()
        leaving = start
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.63) {
            guard leaving == start else { return }
            withAnimation(.table(Table.cardClose, 0.167)) { leaving = nil }
        }
    }

    /// Shown only while calls fall back to the phase-1 alert; the word says what to fix on Android.
    private var callsRow: some View {
        let reason: LocalizedStringKey = switch store.audioState {
        case "off": "Not running"
        case "unsupported": "Not supported"
        default: "Set up there"
        }
        return HStack(spacing: 12) {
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

    private func group<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0, content: content)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16).padding(.top, 24)
    }

    private func row(_ title: LocalizedStringKey, color: Color, chevron: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.app(17)).foregroundStyle(color)
                Spacer()
                if chevron { Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.chevron) }
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct Squash: ViewModifier {
    var y: CGFloat
    func body(content: Content) -> some View { content.scaleEffect(x: 1, y: y, anchor: .top).opacity(y) }
}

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

struct PhoneCard: View {
    @Environment(Store.self) private var store
    /// Just unlinked: the name it had, and since when its ring falls.
    var leaving: (name: String, start: Date)?
    /// Syncs that just ended, and when: their line becomes a tick.
    @State private var ended: [String: Date] = [:]

    var body: some View {
        let linked = store.link == .linked
        let ink = linked ? Palette.phoneInk : Palette.ink
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let leaving {
                    FallingDots(color: Palette.secondary, leaving: leaving.start)
                } else if Motion.shared.awaySince != nil {
                    FallingDots()
                } else {
                    LinkGlyph(linked: linked, color: linked ? Palette.linked : Palette.secondary).scaleEffect(1.6, anchor: .leading).frame(height: 16)
                }
            }
            .modifier(CardRow(index: 0))
            VStack(alignment: .leading, spacing: 2) {
                Text(leaving.map { Fmt.isolate($0.name) } ?? title).font(.app(22, .semibold))
                if leaving == nil { Text(detail).font(.app(15)).foregroundStyle(linked ? ink : Palette.caption) }
            }
            .modifier(CardRow(index: 1))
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
                } else if let at = ended[kind] {
                    SyncDone(name: name, done: done, at: at)
                }
            }
            .modifier(CardRow(index: 2))
            if leaving == nil {
                HStack(spacing: 8) {
                    stat(store.status.flatMap { $0.battery >= 0 ? (Double($0.battery) / 100).formatted(.percent) : nil } ?? "–", "battery")
                    ForEach(simSlots, id: \.0) { slot, carrier in
                        stat(carrier, "SIM \(Fmt.digits(String(slot)))")
                    }
                }
                .modifier(CardRow(index: 3))
            }
        }
        .foregroundStyle(ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(linked ? Palette.linkedBg : Palette.field, in: RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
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

    private var simSlots: [(Int, String)] {
        let sims = store.status?.sims ?? []
        return sims.isEmpty ? [(1, "–")] : sims.map { ($0.sim, $0.carrier.isEmpty ? "–" : $0.carrier) }
    }

    private var title: String {
        let name = Fmt.isolate(store.peerName)
        switch store.link {
        case .linked: return String(localized: "Linked to \(name)")
        case .connecting: return String(localized: "Connecting to \(name)")
        default: return String(localized: "\(name) is out of reach")
        }
    }

    private var detail: String {
        if case .outOfReach(let since) = store.link { return String(localized: "Since \(Fmt.time(since)). Texts arrive when it’s back.") }
        guard let last = store.messages.values.map(\.ts).max() else { return String(localized: "Encrypted.") }
        let when = Date().timeIntervalSince(last) < 60 ? String(localized: "just now") : last.formatted(.relative(presentation: .named))
        return String(localized: "Encrypted. Last text \(when).")
    }

    private func stat(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.app(17, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.app(13))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.stat, in: RoundedRectangle(cornerRadius: 14))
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
