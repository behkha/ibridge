import SwiftUI

/// Demo only (`-demo widget-small` / `widget-medium`): the widget's views as WidgetKit draws them, at the mockup's sizes
/// (158 × 158, 338 × 158) on a wallpaper, from the snapshot the app would write. Linked; out of reach and 20 minutes old;
/// with the Face ID lock on (medium) or with no snapshot (small).
struct WidgetDemo: View {
    @Environment(Store.self) private var store
    var medium: Bool

    var body: some View {
        let now = Date()
        let linked = store.widgetSnapshot(private: false, now: now)
        var away = linked
        away?.linked = false
        away?.since = now.addingTimeInterval(-47 * 60)
        away?.charging = false
        away?.written = now.addingTimeInterval(-20 * 60)
        let hidden = store.widgetSnapshot(private: true, now: now)
        return VStack(spacing: 18) {
            if medium {
                tile(linked, width: 338, now: now)
                tile(hidden, width: 338, now: now)
                tile(away, width: 338, now: now)
            } else {
                HStack(spacing: 18) { tile(linked, width: 158, now: now); tile(away, width: 158, now: now) }
                HStack(spacing: 18) { tile(nil, width: 158, now: now); Color.clear.frame(width: 158, height: 158) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [Color(hex: 0x3B5C94), Color(hex: 0x16233B)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .ignoresSafeArea()
    }

    private func tile(_ s: WidgetSnapshot?, width: CGFloat, now: Date) -> some View {
        StatusWidgetView(snapshot: s, medium: width > 200, now: now)
            .padding(16) // WidgetKit's default content margins on iPhone
            .frame(width: width, height: 158)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
