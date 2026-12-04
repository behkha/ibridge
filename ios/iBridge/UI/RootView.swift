import SwiftUI
import UIKit

struct RootView: View {
    @Environment(Store.self) private var store
    @State var tab: Int
    @State private var pairing = false
    @Namespace private var callSpace

    var body: some View {
        TabView(selection: $tab) {
            MessagesView(onPill: pill)
                .tabItem { Label("Messages", systemImage: "message") }.tag(0)
            CallsView(onPill: pill)
                .tabItem { Label("Calls", systemImage: "phone") }.tag(1)
            KeypadView(onPill: pill)
                .tabItem { Label("Keypad", systemImage: "circle.grid.3x3") }.tag(2)
            ContactsView(onPill: pill)
                .tabItem { Label("Contacts", systemImage: "person.crop.circle") }.tag(3)
            PhoneView()
                .tabItem { Label("Phone", systemImage: "iphone.homebutton") }.tag(4)
        }
        .environment(\.symbolVariants, .none)
        .environment(\.startPairing) { pairing = true }
        .tint(Palette.accent)
        .fullScreenCover(isPresented: $pairing, onDismiss: { Appearance.current.apply() }) { PairingView() }
        .fullScreenCover(item: Binding(get: { store.callShown ? store.activeCall : nil }, set: { if $0 == nil { store.callShown = false } })) { c in
            // The item is the call as it was when the screen opened.
            CallScreen(call: store.activeCall ?? c).zoom(from: Motion.shared.callSource, callSpace)
        }
        .environment(\.callSpace, callSpace)
        .modifier(MotionHost(tab: tab))
        .onAppear { if store.peer == nil || Demo.scenario()?.name.hasPrefix("pairing") == true { pairing = true } }
        // Not after the user's own Unlink, which says nothing.
        .onChange(of: store.peer == nil) { _, unpaired in if unpaired && store.pairingError != nil && !store.isDemo { pairing = true } }
        // A notification tap: the chat goes to Messages (which opens it), a missed call to Calls.
        .onChange(of: store.request, initial: true) { _, r in
            switch r {
            case .chat?: tab = 0
            case .calls?: tab = 1; store.request = nil
            case .phone?: tab = 4; store.request = nil
            case nil: break
            }
        }
        // The widget: a tap opens the Phone tab.
        .onOpenURL { url in if url.scheme == "ibridge", url.host() == "phone" { store.request = .phone } }
        .alert(store.alert ?? "", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func pill() {
        if store.peer == nil { pairing = true } else { Motion.shared.openCard() }
    }

    static func styleTabBar() {
        // iOS 26+: the system's Liquid Glass tab bar (approved "system glass only"); a custom appearance would make it opaque.
        if #available(iOS 26, *) { return }
        let a = UITabBarAppearance()
        a.configureWithOpaqueBackground()
        a.backgroundColor = UIColor(Palette.tabBg)
        a.shadowColor = UIColor(Palette.separator)
        for item in [a.stackedLayoutAppearance, a.inlineLayoutAppearance, a.compactInlineLayoutAppearance] {
            item.normal.iconColor = UIColor(Palette.tabOff)
            item.normal.titleTextAttributes = [.foregroundColor: UIColor(Palette.tabOff), .font: UIFont.systemFont(ofSize: 10, weight: .medium)]
            item.selected.iconColor = UIColor(Palette.accent)
            item.selected.titleTextAttributes = [.foregroundColor: UIColor(Palette.accent), .font: UIFont.systemFont(ofSize: 10, weight: .medium)]
        }
        UITabBar.appearance().standardAppearance = a
        UITabBar.appearance().scrollEdgeAppearance = a
    }
}

/// What plays over every tab, and what starts it.
private struct MotionHost: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    var tab: Int

    func body(content: Content) -> some View {
        let motion = Motion.shared
        content
            .overlay { if let pill = motion.pill { DropCard(pill: pill) } }
            .overlay { FlightLayer() }
            .statusBarHidden(motion.pill != nil && Motion.hidesStatusBar) // its dark digits would not read on the dim
            .onChange(of: store.link) { old, new in motion.link(old, new, inCall: store.inCall) }
            .onChange(of: store.peer == nil) { if store.peer == nil { motion.pill = nil } }
            .onChange(of: store.callShown && store.activeCall != nil) { _, shown in
                guard !shown else { return }
                // After the screen has gone back into its strip. The cover was dark: the window keeps the chosen look.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    Appearance.current.apply()
                    if !store.callShown { motion.callSource = nil }
                }
            }
            .onChange(of: tab) { motion.pill = nil }
            .onChange(of: scenePhase, initial: true) { _, now in
                if now == .background { motion.stop() } else { motion.opened(store.link, inCall: store.inCall, active: now == .active) }
            }
            .onAppear {
                guard Demo.scenario()?.name == "messages-card" else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { motion.openCard(demo: true) }
            }
    }
}

/// "Drop-down card": the pill opens into the phone card, its top edge fixed, the page dimmed behind it.
private struct DropCard: View {
    var pill: CGRect
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var dim = 0.0
    @State private var rows = false
    @State private var full: CGFloat = 0
    @State private var closing = false
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width - 32
            ZStack(alignment: .topTrailing) {
                Color.black.opacity(0.76 * dim)
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Close").accessibilityAddTraits(.isButton)
                PhoneCard()
                    .environment(\.cardRows, rows)
                    .accessibilityFocused($focused)
                    .frame(width: wide)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                    .frame(width: pill.width + (wide - pill.width) * width, height: pill.height + max(full - pill.height, 0) * height, alignment: .topTrailing)
                    .overlay(alignment: .topTrailing) { PillLabel().fixedSize().opacity(1 - min(width * 3, 1)) }
                    .clipShape(RoundedRectangle(cornerRadius: 16 + 6 * width))
                    .padding(.trailing, 16)
                    .padding(.top, pill.minY)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .onAppear {
            Motion.run(.table(Table.cardWidth, 0.2)) { width = 1 }
            Motion.run(.table(Table.cardHeight, 0.215)) { height = 1 }
            Motion.run(.table(Table.dim, 0.183)) { dim = 1 }
            rows = true
            focused = true
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        rows = false
        Motion.run(.table(Table.cardClose, 0.167)) { width = 0; height = 0 }
        Motion.run(.table(Table.undim, 0.183).delay(0.05)) { dim = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { Motion.shared.pill = nil }
    }
}

private struct CardRowsKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// The phone card's parts are there; they come in one after another when it opens from the pill.
    var cardRows: Bool {
        get { self[CardRowsKey.self] }
        set { self[CardRowsKey.self] = newValue }
    }
}
