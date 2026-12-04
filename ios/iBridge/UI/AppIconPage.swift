import SwiftUI
import UIKit

/// Approved "Glyph and colour" (design/mockups/F4-Features.html section 3): the icon large, as it sits in the dock, then a
/// row of glyphs and a row of colours. A tap changes the home screen icon at once; iOS confirms it with its own alert.
struct AppIconPage: View {
    @Environment(Store.self) private var store
    /// A change iOS hasn't confirmed yet: further taps wait for it.
    @State private var changing = false

    var body: some View {
        let current = store.appIcon
        ScrollView {
            VStack(spacing: 0) {
                AppIconView(icon: current, size: 104)
                    .padding(.top, 14).padding(.bottom, 18)
                Dock(icon: current)
                    .padding(.horizontal, 40).padding(.bottom, 22)
                Card {
                    ForEach(AppIcon.Glyph.allCases, id: \.self) { g in
                        Button { choose(AppIcon(glyph: g, colour: current.colour)) } label: {
                            AppIconView(icon: AppIcon(glyph: g, colour: .ink), size: 44)
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(g == current.glyph ? Palette.accent : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(name(g)))
                        .accessibilityAddTraits(g == current.glyph ? .isSelected : [])
                    }
                }
                Card {
                    ForEach(AppIcon.Colour.allCases, id: \.self) { c in
                        Button { choose(AppIcon(glyph: current.glyph, colour: c)) } label: {
                            Circle().fill(Color(hex: c.rgb))
                                .overlay { if c == .white { Circle().strokeBorder(Color(hex: 0xC9CED6), lineWidth: 1) } }
                                .frame(width: 27, height: 27)
                                .padding(3)
                                .overlay(Circle().strokeBorder(c == current.colour ? Palette.accent : .clear, lineWidth: 2))
                                .frame(minWidth: 37, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(name(c)))
                        .accessibilityAddTraits(c == current.colour ? .isSelected : [])
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Palette.groupedBg)
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
    }

    private func choose(_ icon: AppIcon) {
        guard icon != store.appIcon, !changing else { return }
        guard !store.isDemo else { store.appIcon = icon; return } // the Simulator screenshots never touch the real icon
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let before = store.appIcon
        store.appIcon = icon
        changing = true
        // The link on blue is the primary icon: back to it rather than to its alternate copy.
        app.setAlternateIconName(icon == .standard ? nil : icon.setName) { error in
            DispatchQueue.main.async {
                changing = false
                guard error != nil else { return }
                store.appIcon = AppIcon(setName: app.alternateIconName) ?? before
                store.alert = String(localized: "The app icon wasn’t changed. Try again.")
            }
        }
    }

    private func name(_ g: AppIcon.Glyph) -> LocalizedStringKey {
        switch g {
        case .handset: "Handset"
        case .bubble: "Bubble"
        case .link: "Link"
        case .bridge: "Bridge"
        case .keypad: "Keypad"
        case .ib: "iB"
        }
    }

    private func name(_ c: AppIcon.Colour) -> LocalizedStringKey {
        switch c {
        case .green: "Green"
        case .blue: "Blue"
        case .ink: "Ink"
        case .orange: "Orange"
        case .pink: "Pink"
        case .indigo: "Indigo"
        case .teal: "Teal"
        case .white: "White"
        }
    }
}

/// The icon among three stand-in apps on a dock.
private struct Dock: View {
    var icon: AppIcon

    var body: some View {
        HStack(spacing: 0) {
            tile(0x63D2FF, 0x1D8CF8)
            tile(0xFFD75E, 0xFF9F0A)
            AppIconView(icon: icon, size: 60).frame(maxWidth: .infinity)
            tile(0xB4B9C4, 0x7C8493)
        }
        .padding(.horizontal, 10)
        .frame(height: 84)
        .background(Palette.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityHidden(true)
    }

    private func tile(_ top: UInt32, _ bottom: UInt32) -> some View {
        RoundedRectangle(cornerRadius: 13.5, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom))
            .frame(width: 60, height: 60)
            .frame(maxWidth: .infinity)
    }
}

/// A white rounded row of choices.
private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, 6).padding(.vertical, 12)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16).padding(.bottom, 14)
    }
}
