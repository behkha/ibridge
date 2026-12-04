import AudioToolbox
import SwiftUI

// Approved round-2 boards (canvas page "Screens round 2"): K1 Text pad, N2 Quick text.
// Phase 2 (design/mockups/P2-Calls.html): the call key. The Phone tab and Settings are in PhoneView.swift.

/// Round keys. When Android relays calls: a green call key with Text to its left; otherwise the Text pad of phase 1.
struct KeypadView: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    var onPill: () -> Void
    @State private var number = ""
    @State private var path: [Route] = []
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "+", "0", "⌫"]
    /// The system's DTMF key tones (follow the ringer switch); `+` sits where `*` does and plays its tone.
    private let tones: [String: SystemSoundID] = ["0": 1200, "1": 1201, "2": 1202, "3": 1203, "4": 1204, "5": 1205,
                                                  "6": 1206, "7": 1207, "8": 1208, "9": 1209, "+": 1210]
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
            Button {
                number.append(k)
                // Not during a relayed call: CallKit's own keypad plays and sends the call's tones.
                if !store.inCall, let tone = tones[k] { AudioServicesPlaySystemSound(tone) }
            } label: {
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
            .onAppear {
                if let id = store.demoContact, path.isEmpty { path = [.contact(id)] }
                if let q = store.demoQuery, query.isEmpty { query = q }
            }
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
