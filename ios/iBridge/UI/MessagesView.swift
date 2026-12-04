import SwiftUI

struct MessagesView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var onPill: () -> Void
    @State private var query = ""
    @State private var path: [Route] = []
    @State private var moves = ListMoves()

    private var rows: [ThreadRow] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.threads }
        return store.threads.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.last.body.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                TabHeader(title: "Messages", onPill: onPill) { SearchField(text: $query) }
                if let since = Motion.shared.awaySince {
                    OutOfReachStrip(name: store.peerName, since: since,
                                    message: "\(store.peerName) is out of reach since \(Fmt.time(since)). Texts arrive when it’s back.")
                        .transition(.opacity)
                }
                if let code = store.freshCode, query.isEmpty { CodeCard(code: code) }
                List {
                    ForEach(rows) { row in
                        let pin = Label(row.pinned ? "Unpin" : "Pin", systemImage: row.pinned ? "pin.slash" : "pin")
                        Button { fly(row, contact: false) { path = [.chat(Chat(thread: row.id, addr: row.addr))] } } label: {
                            ThreadCell(row: row)
                                .modifier(PushedRow(id: row.id, moves: moves))
                        }
                            .buttonStyle(.plain)
                            .accessibilityAction(named: "Contact") { if let c = store.contact(for: row.addr) { path = [.contact(c.id)] } }
                            .overlay(alignment: .topLeading) {
                                PhotoTap(contact: store.contact(for: row.addr), size: 48) { r in fly(row, contact: true) { path = [r] } }
                                    .padding(.leading, 16).padding(.top, Font.isPersian ? 8 : 10)
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden) // the cell draws its own
                            .listRowBackground(row.pinned ? Palette.codeBg : Palette.page)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button { store.togglePin(chat: row.addr) } label: { pin }.tint(Palette.fill)
                            }
                            // Only while Android relays calls and is in reach; a sender without a number can't be called.
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if callable(row) {
                                    Button { central?.calls.dial(row.addr) } label: { Label("Call", systemImage: "phone.fill") }.tint(Palette.call)
                                }
                            }
                            .contextMenu {
                                Button { store.togglePin(chat: row.addr) } label: { pin }
                                if row.spam {
                                    Button { store.markNotSpam(row.addr) } label: { Label("Not spam", systemImage: "checkmark.circle") }
                                }
                                if callable(row) {
                                    Button { central?.calls.dial(row.addr) } label: { Label("Call", systemImage: "phone") }
                                }
                            }
                    }
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 0)
                .onChange(of: query.isEmpty ? rows.map { ListMoves.Key(id: $0.id, last: $0.last.id) } : []) { old, new in
                    if store.syncProgress == nil, let m = ListMoves.between(old, new) { moves = m }
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .background(Palette.page)
            .navigationTitle("Messages") // the back button's label in a conversation
            .toolbar(.hidden, for: .navigationBar)
            .routes($path)
        }
        .onAppear {
            if let t = store.demoThread, path.isEmpty, let row = store.threads.first(where: { $0.id == t }) { path = [.chat(Chat(thread: t, addr: row.addr))] }
        }
        .onChange(of: store.request, initial: true) { _, r in
            guard case .chat(let addr)? = r else { return }
            store.request = nil
            path = [.chat(Chat(thread: store.threadID(for: addr), addr: addr))]
        }
    }

    private func callable(_ row: ThreadRow) -> Bool {
        store.canCall && Store.dialable(row.addr)
    }
}

private extension MessagesView {
    func fly(_ row: ThreadRow, contact: Bool, push: () -> Void) {
        Flight.shared.go("row." + row.id, name: Fmt.digits(row.title == row.addr ? Fmt.phone(row.title) : row.title),
                         tint: store.tintColor(for: row.addr, title: row.title),
                         image: store.photos.image(store.contact(for: row.addr), large: contact), contact: contact, push: push)
    }
}

private struct ThreadCell: View {
    @Environment(Store.self) private var store
    var row: ThreadRow

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if row.spam {
                SpamAvatar(size: 48)
            } else {
                Avatar(title: Fmt.digits(row.title), tint: store.tintColor(for: row.addr, title: row.title), image: store.photos.image(store.contact(for: row.addr)))
                    .flightMark("row." + row.id + ".photo")
            }
            VStack(alignment: .leading, spacing: Font.isPersian ? 0 : 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.title == row.addr ? Fmt.ltr(Fmt.phone(row.title)) : Fmt.digits(row.title)).font(.app(Font.isPersian ? 16 : 17, .semibold))
                        .foregroundStyle(row.spam ? Palette.preview : Palette.ink).lineLimit(1)
                        .flightMark("row." + row.id + ".name")
                    Spacer(minLength: 0)
                    if row.pinned {
                        Image(systemName: "pin.fill").font(.system(size: 13)).foregroundStyle(Palette.accent).accessibilityLabel("Pinned").padding(.trailing, -3)
                    }
                    Text(Fmt.when(row.last.ts)).font(.app(Font.isPersian ? 14 : 15)).foregroundStyle(Palette.secondary)
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.last.body)
                            .font(.app(Font.isPersian ? 14 : 15)).foregroundStyle(row.spam ? Palette.numberTint : Palette.preview)
                            .multilineTextAlignment(.leading)
                            .lineLimit(row.spam ? 1 : 2).lineSpacing(Font.isPersian ? 4 : 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.layoutDirection, Fmt.isRTL(row.last.body) ? .rightToLeft : .leftToRight) // each preview in its own direction
                        if row.spam { SpamTag() }
                    }
                    if row.unread > 0 {
                        RollText(text: Fmt.digits("\(row.unread)"))
                            .font(.app(13, .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
                            .background(Palette.fill, in: Capsule())
                    }
                }
            }
            .padding(.bottom, Font.isPersian ? 8 : 10)
            .overlay(alignment: .bottom) { Rectangle().fill(row.pinned ? Palette.pinnedSeparator : Palette.separator).frame(height: 1) }
        }
        .padding(.horizontal, 16).padding(.top, Font.isPersian ? 8 : 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Where a conversation opens: a known thread, or just a number (from Keypad or Contacts).
struct Chat: Hashable {
    var thread: String?
    var addr: String
}

/// Approved C1 "Native" (canvas page Screens round 2): iOS bubbles, the SIM in the composer, inline retry.
struct ConversationView: View {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    var chat: Chat
    /// The pin the bar shows, newest first.
    @State private var pinShown = 0
    /// The newest text is on screen (a sentinel under it is), so a new one scrolls into view.
    @State private var atBottom = true
    /// Incoming texts that arrived while scrolled up: the jump button's badge.
    @State private var unseen = 0
    /// The texts there when it opened, and those that rose since.
    @State private var known: Set<String>?
    @State private var opened = Date.now

    var body: some View {
        // A "to:" thread holds only queued texts: once Android's copy arrives, the number's real thread takes over.
        let thread = chat.thread.flatMap { $0.hasPrefix("to:") ? nil : $0 } ?? store.threadID(for: chat.addr)
        let items = thread.map(store.conversation) ?? []
        let addr = items.last?.addr ?? chat.addr
        let title = items.last?.name ?? store.contactName(for: addr) ?? Fmt.phone(addr)
        let sims = store.status?.sims.count ?? 0
        let sim = items.last.flatMap { $0.sim > 0 ? $0.sim : nil } ?? store.status?.sims.first?.sim // 0: a queued text on the default SIM
        let spam = Set(items.filter(store.isSpam).map(\.id))
        VStack(spacing: 0) {
            titleLines(title, addr)
            if !spam.isEmpty {
                SpamBanner { store.markNotSpam(addr) }.padding(.horizontal, 16).padding(.bottom, 6)
            }
            CallStrip().padding(.horizontal, 16).padding(.top, 4)
            if let since = Motion.shared.awaySince {
                OutOfReachStrip(name: store.peerName, since: since,
                                message: "\(Fmt.isolate(store.peerName)) is out of reach since \(Fmt.time(since)). Texts arrive when it’s back.")
                    .padding(.top, 4)
                    .transition(.opacity)
            }
            ScrollViewReader { proxy in
                let pins = store.pins(in: items)
                if !pins.isEmpty {
                    let shown = min(pinShown, pins.count - 1)
                    PinBar(text: pins[shown].body, index: shown, count: pins.count) {
                        withAnimation { proxy.scrollTo(pins[shown].id, anchor: .center) }
                        pinShown = (shown + 1) % pins.count
                    } unpin: {
                        store.togglePin(text: pins[shown], in: items)
                        pinShown = 0
                    }
                }
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, m in
                            let prev = i > 0 ? items[i - 1] : nil
                            let next = i + 1 < items.count ? items[i + 1] : nil
                            if prev.map({ !Calendar.current.isDate($0.ts, inSameDayAs: m.ts) }) ?? true {
                                Text(Fmt.day(m.ts)).font(.app(12, .semibold)).foregroundStyle(Palette.secondary)
                                    .padding(.top, 8).padding(.bottom, 4)
                            }
                            Bubble(message: m, lastInGroup: next.map { !Self.sameGroup(m, $0) } ?? true, canRetry: store.peer != nil,
                                   waiting: String(localized: "Waiting for \(Fmt.isolate(store.peerName))"),
                                   pinned: store.pinnedTexts[m.id] != nil, spam: spam.contains(m.id),
                                   // A text still in the outbox has no Android id to pin by.
                                   togglePin: m.id.hasPrefix("out-") ? nil : { pinShown = 0; store.togglePin(text: m, in: items) }) {
                                // Resend; the new copy replaces the failed one here (Android keeps its own record).
                                store.retry(m)
                            }
                            .modifier(RisingBubble(fresh: isFresh(m), delay: 0.233 * Double(items[..<i].reversed().prefix(2).prefix { isFresh($0) }.count)) {
                                known?.insert(m.id)
                            })
                            .id(m.id)
                        }
                        // iOS 17 has no scroll geometry to read: a lazy stack shows this only while the bottom is on screen.
                        Color.clear.frame(height: 1).id(Self.bottom)
                            .onAppear { atBottom = true; unseen = 0 }
                            .onDisappear { atBottom = false }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: items.last?.id) { old, _ in
                    // Follow a new text only when already at the bottom or when it is one sent from here; otherwise count it.
                    let start = old.flatMap { o in items.firstIndex { $0.id == o } }.map { $0 + 1 } ?? items.count
                    let fresh = items[min(start, items.count)...]
                    if atBottom || items.last?.incoming == false {
                        proxy.scrollTo(items.last?.id, anchor: .bottom)
                    } else {
                        unseen += fresh.filter(\.incoming).count
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !atBottom {
                        JumpButton(count: unseen) { withAnimation { proxy.scrollTo(Self.bottom, anchor: .bottom) } }
                            .padding(.trailing, 16).padding(.bottom, 12)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: atBottom)
                .onAppear {
                    guard let n = store.demoJump, let first = items.first?.id else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1))
                        proxy.scrollTo(first, anchor: .top)
                        unseen = n
                    }
                }
            }
            Clip(start: Flight.shared.job?.start, length: 0.5) { t in
                Composer(addr: addr, sim: sim, showSim: sims > 1).offset(y: 100 * pow(1 - Table.ramp(t, 0.1, 0.5), 3))
            }
        }
        .background(Palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                let contact = store.contact(for: addr)
                let avatar = Avatar(title: Fmt.digits(title), tint: store.tintColor(for: addr, title: title), size: 38, image: store.photos.image(contact))
                    .flightMark("page.photo").opacity(Flight.shared.job == nil ? 1 : 0)
                if items.last.map(store.isSpam) == true {
                    SpamAvatar(size: 38)
                } else if let contact {
                    NavigationLink(value: Route.contact(contact.id)) { avatar }.buttonStyle(.plain).accessibilityLabel(contact.name)
                } else {
                    avatar
                }
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        // Read as seen: on open, on each new text while open, and on coming back to the app.
        .onAppear {
            seen(thread)
            if known == nil { known = Set(items.map(\.id)); opened = .now }
        }
        .onChange(of: thread) { seen(thread) }
        .onChange(of: items.last?.id) { seen(thread) }
        .onChange(of: scenePhase) { seen(thread) }
        .onChange(of: store.locked) { seen(thread) }
        .onChange(of: covered) { seen(thread) }
        .onDisappear { if store.openThread == thread { store.openThread = nil } }
    }

    /// Name and number under the photo in the bar; both open the contact, like the photo.
    @ViewBuilder private func titleLines(_ title: String, _ addr: String) -> some View {
        let lines = VStack(spacing: 2) {
            Text(title == Fmt.phone(addr) ? Fmt.ltr(title) : Fmt.digits(title)).font(.app(16, .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                .flightMark("page.name").opacity(Flight.shared.job == nil ? 1 : 0)
            if title != Fmt.phone(addr) {
                Text(Fmt.phone(addr, localDigits: false)).font(.app(12)).foregroundStyle(Palette.secondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(.horizontal, 60).padding(.top, -10).padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        if let contact = store.contact(for: addr) {
            NavigationLink(value: Route.contact(contact.id)) { lines }.buttonStyle(.plain)
        } else {
            lines
        }
    }

    /// The call screen is over this one.
    private var covered: Bool { store.callShown && store.activeCall != nil }

    private func seen(_ thread: String?) {
        // Behind the lock cover or the call screen nothing is read.
        let visible = scenePhase == .active && !store.locked && !covered
        store.openThread = visible ? thread : nil
        if visible, let thread { store.markRead(thread: thread) }
    }

    /// Arrived since it opened. Android's copy of a text sent from here replaces the queued one, which rose already.
    private func isFresh(_ m: SMS) -> Bool {
        guard let known else { return false }
        // Older than this visit: a sync brought it.
        return !known.contains(m.id) && m.ts > opened.addingTimeInterval(-15) && (m.incoming || m.id.hasPrefix("out-"))
    }

    private static let bottom = "bottom"

    /// Same direction, same day, under 10 minutes apart: one group, one time label.
    static func sameGroup(_ a: SMS, _ b: SMS) -> Bool {
        a.dir == b.dir && Calendar.current.isDate(a.ts, inSameDayAs: b.ts) && b.ts.timeIntervalSince(a.ts) < 600
    }
}

/// The conversation's pinned texts: a tap goes to the one shown and moves on to the next.
private struct PinBar: View {
    var text: String
    var index: Int
    var count: Int
    var tap: () -> Void
    var unpin: () -> Void

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                VStack(spacing: 3) {
                    ForEach(0..<count, id: \.self) { i in
                        Capsule().fill(i == index ? Palette.accent : Palette.pinOff).frame(width: 3)
                    }
                }
                .frame(height: 34)
                Text(text.replacingOccurrences(of: "\n", with: " "))
                    .font(.app(15)).foregroundStyle(Palette.ink).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, Fmt.isRTL(text) ? .rightToLeft : .leftToRight)
                Image(systemName: "pin.fill").font(.system(size: 16)).foregroundStyle(Palette.accent)
            }
            .padding(.horizontal, 16).frame(height: 52)
            .background(Palette.page)
            .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.separator).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button(action: unpin) { Label("Unpin", systemImage: "pin.slash") } }
        .accessibilityLabel("Pinned text")
        .accessibilityValue(text)
    }
}

/// The text field and Send. Its own view, so typing redraws only this, not the whole conversation.
private struct Composer: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var addr: String
    var sim: Int?
    var showSim: Bool
    @State private var draft = ""
    @State private var dictation = Dictation()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let live = store.peer != nil // while out of reach, texts wait in the outbox
        let away: Bool = { if case .outOfReach = store.link { return true }; return false }()
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let placeholder: String = {
            if away { return String(localized: "\(Fmt.isolate(store.peerName)) is out of reach") }
            if showSim, let sim { return String(localized: "Text from SIM \(Fmt.digits(String(sim)))") }
            return String(localized: "Text")
        }()
        // While the field is empty, and while listening (the words fill it); never during a call.
        let mic = (empty || dictation.running) && !store.inCall && (dictation.available || store.isDemo)
        HStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 0) {
                TextField("", text: $draft, prompt: Text(placeholder).foregroundStyle(Palette.secondary), axis: .vertical)
                    .foregroundStyle(Palette.ink)
                    .accessibilityLabel(placeholder)
                    .font(.app(Font.isPersian ? 16 : 17)).lineLimit(1...5)
                    .padding(.leading, 14).padding(.trailing, mic ? 2 : 14).padding(.vertical, 7)
                if mic {
                    Button { toggleDictation() } label: {
                        Image(systemName: dictation.running ? "mic.fill" : "mic")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(dictation.running ? Palette.accent : Palette.secondary)
                            .frame(width: 34, height: 36)
                            .contentShape(Rectangle().inset(by: -4))
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 2)
                    .accessibilityLabel(dictation.running ? "Stop dictation" : "Dictate")
                }
            }
            .frame(minHeight: 36)
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(dictation.running ? Palette.accent : Palette.separator))
            Button {
                dictation.stop()
                central?.sendText(to: addr, body: draft, sim: sim) // reply on the SIM the conversation uses
                draft = ""
            } label: {
                Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(live && !empty ? Palette.fill : Palette.disabled, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(empty || !live)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Palette.page)
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
        .onAppear {
            if let words = store.demoDictation { draft = words; dictation.demo() }
        }
        .onDisappear { dictation.stop() }
        .onChange(of: scenePhase) { _, p in if p != .active { dictation.stop() } }
        .onChange(of: store.inCall) { _, call in if call { dictation.stop(releaseAudio: false) } } // the call owns the audio now
    }

    private func toggleDictation() {
        if dictation.running { dictation.stop(); return }
        guard !store.inCall else { return }
        let before = draft
        dictation.start(allowed: { !store.inCall && store.ringing == nil }) { words in draft = before.isEmpty ? words : before + " " + words }
    }
}

/// Bottom-trailing in a conversation while the newest text is off screen; the badge counts texts that came meanwhile.
private struct JumpButton: View {
    var count: Int
    var tap: () -> Void

    var body: some View {
        Button(action: tap) {
            Image(systemName: "arrow.down").font(.system(size: 18, weight: .bold)).foregroundStyle(Palette.accent)
                .frame(width: 44, height: 44)
                .background(Palette.card, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(Fmt.digits(count > 99 ? "99+" : "\(count)"))
                            .font(.app(12, .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                            .background(Palette.accent, in: Capsule())
                            .padding(.trailing, -4).padding(.top, -6) // padding, not offset: it mirrors in Persian
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Newest texts")
        .accessibilityValue(count > 0 ? Text("\(count) new") : Text(""))
    }
}

private struct Bubble: View {
    var message: SMS
    var lastInGroup: Bool
    var canRetry: Bool
    var waiting: String
    var pinned: Bool
    /// Possible spam: its links stay plain text until the sender is marked "Not spam".
    var spam = false
    var togglePin: (() -> Void)?
    var retry: () -> Void

    /// Links open (Safari, or the app that owns them), except in possible spam, where they are greyed and dotted.
    private var text: AttributedString {
        var a = AttributedString(message.body)
        for l in Spam.links(in: message.body) {
            guard let lo = AttributedString.Index(l.range.lowerBound, within: a), let hi = AttributedString.Index(l.range.upperBound, within: a) else { continue }
            if spam {
                a[lo..<hi].foregroundColor = Palette.numberTint
                a[lo..<hi].underlineStyle = Text.LineStyle(pattern: .dot)
            } else if let url = URL(string: l.url) {
                a[lo..<hi].link = url
                a[lo..<hi].underlineStyle = .single
            }
        }
        return a
    }

    var body: some View {
        let m = message
        let tail: CGFloat = lastInGroup ? 6 : 18
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: m.incoming ? tail : 18,
                                           bottomTrailingRadius: m.incoming ? 18 : tail, topTrailingRadius: 18)
        VStack(alignment: m.incoming ? .leading : .trailing, spacing: 2) {
            Text(text)
                .tint(m.incoming ? Palette.accent : .white)
                .font(.app(Font.isPersian || Fmt.isRTL(m.body) ? 16 : 17)).lineSpacing(Font.isPersian || Fmt.isRTL(m.body) ? 6 : 2)
                .multilineTextAlignment(.leading)
                // Each text runs in its own direction: Persian aligns right even in the English app, and vice versa.
                .environment(\.layoutDirection, Fmt.isRTL(m.body) ? .rightToLeft : .leftToRight)
                .foregroundStyle(m.incoming ? Palette.ink : .white)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(m.incoming ? Palette.field : Palette.fill, in: shape)
                .compositingGroup()
                .opacity(m.incoming || m.state == "ok" ? 1 : 0.88)
                .contentShape(.contextMenuPreview, shape)
                .contextMenu {
                    Button { UIPasteboard.general.string = m.body } label: { Label("Copy", systemImage: "doc.on.doc") }
                    if let togglePin {
                        Button(action: togglePin) { Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") }
                    }
                }
                .frame(maxWidth: 292, alignment: m.incoming ? .leading : .trailing)
            if m.state == "failed" && !m.incoming {
                Button(action: retry) {
                    Label("Not sent. Tap to retry", systemImage: "exclamationmark.circle")
                        .font(.app(13, .semibold)).foregroundStyle(Palette.missed)
                }
                .buttonStyle(.plain)
                .disabled(!canRetry)
                .padding(.horizontal, 6).padding(.bottom, 6)
                .transition(.opacity)
            } else if m.state == "queued" && lastInGroup {
                Text(waiting).font(.app(12)).foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 6).padding(.bottom, 6)
            } else if lastInGroup || pinned {
                HStack(spacing: 4) {
                    if pinned { Image(systemName: "pin.fill").font(.system(size: 10)).accessibilityLabel("Pinned") }
                    if lastInGroup { Text(Fmt.time(m.ts)).font(.app(12)) }
                }
                    .foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 6).padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: m.incoming ? .leading : .trailing)
        .animation(.easeInOut(duration: 0.2), value: m.state)
    }
}

/// Possible spam's avatar: the warning sign on grey.
struct SpamAvatar: View {
    var size: CGFloat

    var body: some View {
        Image(systemName: "exclamationmark.triangle").font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(Palette.away)
            .frame(width: size, height: size)
            .background(Palette.field, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct SpamTag: View {
    var body: some View {
        Text("Possible spam").font(.app(12, .semibold)).foregroundStyle(Palette.awayInk)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Palette.awayBg, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Above a conversation with possible spam. Nothing is deleted or blocked; "Not spam" clears it for this sender.
private struct SpamBanner: View {
    var notSpam: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Label { Text("Possible spam. The link is switched off.") } icon: {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 16, weight: .medium))
            }
            .font(.app(14)).foregroundStyle(Palette.awayInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: notSpam) {
                Text("Not spam").font(.app(14, .semibold)).foregroundStyle(Palette.accent)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 0)
        .background(Palette.awayBg, in: RoundedRectangle(cornerRadius: 12))
    }
}
