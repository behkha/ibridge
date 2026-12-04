import SwiftUI

// Approved "Fading poster" and "Phone-app posters" (design/mockups/F3-Features.html).

/// Where a tab's stack can go: a conversation, a contact's page, or the Phone tab's Settings and All activity.
enum Route: Hashable {
    case chat(Chat)
    case contact(String)
    case settings
    case activity
    case appIcon
}

private struct OpenRouteKey: EnvironmentKey {
    static let defaultValue: (Route) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Goes further in the tab's stack.
    var openRoute: (Route) -> Void {
        get { self[OpenRouteKey.self] }
        set { self[OpenRouteKey.self] = newValue }
    }
}

extension View {
    func routes(_ path: Binding<[Route]>) -> some View {
        navigationDestination(for: Route.self) { r in
            Group {
                switch r {
                case .chat(let c): ConversationView(chat: c)
                case .contact(let id): ContactPage(id: id)
                case .settings: SettingsPage()
                case .activity: ActivityPage()
                case .appIcon: AppIconPage()
                }
            }
            .environment(\.openRoute) { path.wrappedValue.append($0) }
        }
    }
}

private extension View {
    /// iOS 26 darkens a scroll view's edge under the bar; the poster runs up to the screen's edge as it is.
    @ViewBuilder func flatTop() -> some View {
        if #available(iOS 26, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

/// The photo of a row opens the contact; the rest of the row keeps its own tap.
struct PhotoTap: View {
    var contact: Contact?
    var size: CGFloat
    var open: (Route) -> Void

    var body: some View {
        if let contact {
            Button { open(.contact(contact.id)) } label: { Color.clear.frame(width: size, height: size).contentShape(Circle()) }
                .buttonStyle(.plain)
                .accessibilityHidden(true) // the row has a named action for it
        }
    }
}

/// A favorite: the photo, or the contact's colour with large pale initials.
struct Poster: View {
    @Environment(Store.self) private var store
    var contact: Contact
    var width: CGFloat = 80
    var height: CGFloat = 120

    var body: some View {
        let tint = store.tintColor(for: contact.phones.first?.n ?? contact.id, title: contact.name)
        ZStack {
            tint
            if let image = store.photos.image(contact, large: true) {
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }
            } else {
                Initials(title: contact.name, size: 50).opacity(0.62)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

private struct Initials: View {
    var title: String
    var size: CGFloat

    var body: some View {
        let i = Fmt.initials(title)
        Group {
            if i.isEmpty { Image(systemName: "person.fill").font(.system(size: size)) } else { Text(i).font(.app(i.count > 1 ? size * 0.74 : size, .bold)) }
        }
        .foregroundStyle(.white)
    }
}

struct ContactPage: View {
    @Environment(Store.self) private var store
    @Environment(\.central) private var central
    @Environment(\.openRoute) private var openRoute
    @Environment(\.colorScheme) private var scheme
    var id: String
    /// Several numbers: what the one picked is for.
    @State private var picking: Purpose?

    private enum Purpose { case call, text }

    var body: some View {
        if let c = store.contacts.first(where: { $0.id == id }) { page(c) } else { Palette.page }
    }

    private func page(_ c: Contact) -> some View {
        let image = store.photos.image(c, large: true)
        let favorite = store.isFavorite(c)
        return ScrollView {
            VStack(spacing: 0) {
                ZStack {
                    store.tintColor(for: c.phones.first?.n ?? c.id, title: c.name)
                    if let image {
                        // An overlay: a filling image must not widen the page.
                        Color.clear.overlay(alignment: .top) { Image(uiImage: image).resizable().scaledToFill() }
                    } else {
                        Initials(title: c.name, size: 230).opacity(0.42).padding(.bottom, 60)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 452)
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(stops: [.init(color: Palette.page.opacity(0), location: 0), .init(color: Palette.page.opacity(0.75), location: 0.6), .init(color: Palette.page, location: 0.92)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 190)
                }
                .overlay(alignment: .top) {
                    // White status bar and back key over a bright photo.
                    if scheme == .dark, image != nil {
                        LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
                    }
                }
                .accessibilityHidden(true)
                Text(c.name).font(.app(34, .bold)).foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center)
                    .flightMark("page.name").opacity(Flight.shared.job == nil ? 1 : 0)
                    .padding(.horizontal, 20).padding(.top, -26)
                HStack(spacing: 10) {
                    action("Call", "phone.fill", tint: .white, fill: Palette.call) { pick(.call, c) }
                        .disabled(!store.canCall || c.phones.isEmpty)
                    action("Text", "message", tint: Palette.accent, fill: Palette.codeBg) { pick(.text, c) }
                        .disabled(c.phones.isEmpty)
                    action("Favorite", favorite ? "star.fill" : "star", tint: Palette.accent, fill: Palette.codeBg) { store.toggleStar(c) }
                        .accessibilityAddTraits(favorite ? .isSelected : [])
                }
                .padding(16)
                ForEach(Array(c.phones.enumerated()), id: \.offset) { i, p in
                    NavigationLink(value: Route.chat(Chat(thread: nil, addr: p.n))) {
                        VStack(alignment: .leading, spacing: 1) {
                            if !p.label.isEmpty { Text(p.label).font(.app(13)).foregroundStyle(Palette.secondary) }
                            Text(Fmt.ltr(Fmt.phone(p.n))).font(.app(17)).foregroundStyle(Palette.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .overlay(alignment: .bottom) { if i < c.phones.count - 1 { Rectangle().fill(Palette.separator).frame(height: 1) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(Array((c.dates ?? []).enumerated()), id: \.offset) { _, d in
                    if let value = ContactDates.text(d) { info(ContactDates.label(d), value) }
                }
                if let note = c.note { info(String(localized: "notes"), note, size: 15) }
            }
        }
        .flatTop()
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .top) { CallStrip().padding(.horizontal, 16).padding(.top, 4) }
        .background(Palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .confirmationDialog(c.name, isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), titleVisibility: .visible, presenting: picking) { purpose in
            ForEach(Array(c.phones.enumerated()), id: \.offset) { _, p in
                let title = (p.label.isEmpty ? "" : p.label + "  ") + Fmt.ltr(Fmt.phone(p.n))
                Button(title) { if purpose == .call { central?.calls.dial(p.n) } else { openRoute(.chat(Chat(thread: nil, addr: p.n))) } }
            }
        }
        .onAppear { central?.wantPhoto(c) }
        .onChange(of: c.photo) { central?.wantPhoto(c) }
    }

    /// A birthday, another date or the notes: label on top, value selectable (contract stage 2, features 8 and 9).
    private func info(_ label: String, _ value: String, size: CGFloat = 17) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.app(13)).foregroundStyle(Palette.secondary)
            Text(value).font(.app(size)).foregroundStyle(Palette.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private func pick(_ purpose: Purpose, _ c: Contact) {
        guard c.phones.count == 1, let p = c.phones.first else { picking = purpose; return }
        if purpose == .call { central?.calls.dial(p.n) } else { openRoute(.chat(Chat(thread: nil, addr: p.n))) }
    }

    private func action(_ title: LocalizedStringKey, _ icon: String, tint: Color, fill: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(fill, in: RoundedRectangle(cornerRadius: 16))
                Text(title).font(.app(13)).foregroundStyle(Palette.ink)
            }
        }
        .buttonStyle(FilledButtonStyle())
    }
}
