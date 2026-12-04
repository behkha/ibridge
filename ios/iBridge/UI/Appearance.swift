import SwiftUI
import UIKit

/// Light, Dark or the iPhone's own, kept across launches. Put on every window, so sheets and dialogs follow;
/// `preferredColorScheme(nil)` would not go back to the iPhone's.
enum Appearance: String, CaseIterable {
    case light, dark, system

    static let key = "appearance"
    static var current: Appearance { UserDefaults.standard.string(forKey: key).flatMap(Appearance.init) ?? .system }

    var style: UIUserInterfaceStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: .unspecified
        }
    }

    /// What it looks like now. The screen's traits are the iPhone's own: the windows' carry the choice.
    var scheme: ColorScheme {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        }
    }

    @MainActor static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    @MainActor func apply() { for w in Self.windows { w.overrideUserInterfaceStyle = style } }

    /// Chooses it, with the soft disc from `point` (in the window) when the look changes.
    @MainActor func choose(from point: CGPoint) {
        let old = Appearance.current
        guard old != self else { return }
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        guard old.scheme != scheme, Motion.frozen == nil, let window = Self.windows.first(where: \.isKeyWindow) else { apply(); return }
        if Motion.calm {
            UIView.transition(with: window, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { apply() }
        } else {
            Reveal.run(in: window, from: point, dark: scheme == .dark) { apply() }
        }
    }
}

/// Puts the chosen look on the app's window before its first frame.
struct AppearanceKeeper: UIViewRepresentable {
    func makeUIView(context: Context) -> Keeper { Keeper() }
    func updateUIView(_ view: Keeper, context: Context) {}

    final class Keeper: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = Appearance.current.style
        }
    }
}

/// The old screen fades to grey (0–80 ms), then a soft-edged hole opens over the new one (67–150 ms; to light, twice that).
@MainActor
private enum Reveal {
    static func run(in window: UIWindow, from point: CGPoint, dark: Bool, change: () -> Void) {
        let bounds = window.bounds
        let picture = UIGraphicsImageRenderer(bounds: bounds).image { _ in window.drawHierarchy(in: bounds, afterScreenUpdates: false) }
        let cover = UIImageView(image: picture)
        cover.frame = bounds
        let grey = CALayer()
        grey.frame = bounds
        grey.backgroundColor = UIColor(white: dark ? 0.86 : 0.16, alpha: 1).cgColor // a light flash over a dark screen would glare
        cover.layer.addSublayer(grey)
        let reach = hypot(max(point.x, bounds.width - point.x), max(point.y, bounds.height - point.y))
        let soft: CGFloat = 160
        let half = reach + soft
        let hole = CAGradientLayer()
        hole.type = .radial
        hole.frame = CGRect(x: point.x - half, y: point.y - half, width: 2 * half, height: 2 * half)
        hole.startPoint = CGPoint(x: 0.5, y: 0.5)
        hole.endPoint = CGPoint(x: 1, y: 1)
        hole.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
        let closed: [NSNumber] = [0, 0, 0, 1]
        let open: [NSNumber] = [0, NSNumber(value: Double(reach / half)), 1, 1]
        hole.locations = open
        cover.layer.mask = hole
        window.addSubview(cover)
        change()
        window.layoutIfNeeded()

        let k = dark ? 1.0 : 2.0
        CATransaction.begin()
        CATransaction.setCompletionBlock { cover.removeFromSuperview() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.08 * k
        grey.add(fade, forKey: "fade")
        let wipe = CABasicAnimation(keyPath: "locations")
        wipe.fromValue = closed
        wipe.toValue = open
        wipe.beginTime = CACurrentMediaTime() + 0.067 * k
        wipe.duration = 0.083 * k
        wipe.fillMode = .backwards
        hole.add(wipe, forKey: "wipe")
        CATransaction.commit()
    }
}

/// Light, Dark, System: three parts and a thumb that slides between them.
struct AppearancePicker: View {
    @AppStorage(Appearance.key) private var stored = Appearance.system.rawValue
    @Environment(\.layoutDirection) private var direction
    @State private var frame = CGRect.zero

    var body: some View {
        let chosen = Appearance(rawValue: stored) ?? .system
        HStack(spacing: 0) {
            ForEach(Appearance.allCases, id: \.self) { a in
                Button { choose(a) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: icon(a)).font(.system(size: 15, weight: .medium))
                        Text(title(a)).font(.app(15, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity).frame(height: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(a == chosen ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            GeometryReader { g in
                let part = g.size.width / 3
                RoundedRectangle(cornerRadius: 9).fill(Palette.thumb)
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                    .frame(width: part)
                    .offset(x: part * CGFloat(Appearance.allCases.firstIndex(of: chosen) ?? 0)) // mirrored in Persian
                    .animation(Motion.calm ? nil : .table(Table.thumb, 0.233), value: chosen)
            }
        }
        .padding(3)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 12))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }

    private func choose(_ a: Appearance) {
        let part = frame.width / 3
        var i = CGFloat(Appearance.allCases.firstIndex(of: a) ?? 0)
        if direction == .rightToLeft { i = 2 - i }
        a.choose(from: CGPoint(x: frame.minX + part * (i + 0.5), y: frame.midY))
    }

    private func icon(_ a: Appearance) -> String {
        switch a {
        case .light: "sun.max"
        case .dark: "moon"
        case .system: "circle.lefthalf.filled"
        }
    }

    private func title(_ a: Appearance) -> LocalizedStringKey {
        switch a {
        case .light: "Light"
        case .dark: "Dark"
        case .system: "System"
        }
    }
}
